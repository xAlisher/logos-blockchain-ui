{
  description = "Blockchain UI plugin for the Logos application";

  # Pull pre-built artifacts from the self-hosted Logos Attic cache(Nix binary cache).
  nixConfig = {
    extra-substituters = [ "https://cache.nix.logos.co/public" ];
    extra-trusted-public-keys = [ "public:l4HrXgL4nw246+LBh2SOJyhz64BoGegOYLheT/iIAPU=" ];
  };

  inputs = {
    logos-module-builder.url = "github:logos-co/logos-module-builder";
    nix-bundle-lgx.url = "github:logos-co/nix-bundle-lgx";
    blockchain_module.url = "github:logos-blockchain/logos-blockchain-module?ref=0.4.0";
    # TODO(logos-co/logos-liblogos#219): here only to sample the node module's
    # CPU and memory. liblogos measures both already but exposes them to hosts
    # alone, so this app resolves the PID through modules_state and samples it
    # with the same library liblogos uses. Goes away with the input, the
    # external_libraries entry and EXTERNAL_LIBS in CMakeLists.txt.
    process-stats.url = "github:logos-co/process-stats";
    # contracts/intents.lidl, for the backend's modules().bind_intents(): the
    # file only, so nothing of intents_module is built or bundled.
    logos-intents-module = {
      url = "github:logos-co/logos-intents-module";
      inputs.logos-module-builder.follows = "logos-module-builder";
    };
  };

  outputs = inputs@{ logos-module-builder, logos-intents-module, ... }:
    let
      module = logos-module-builder.lib.mkLogosQmlModule {
        src = ./.;
        configFile = ./metadata.json;
        flakeInputs = inputs;

        externalLibInputs = {
          process_stats = inputs.process-stats;
        };
      };

      # This module does not cross-build to Windows, so its per-system outputs
      # leave the x86_64-windows cross out. TODO: the builder's `excludeSystems`
      # once logos-co/logos-module-builder#284 is merged.
      systemsOf = attrs: builtins.removeAttrs attrs [ "x86_64-windows" ];

      pkgsFor = system: logos-module-builder.inputs.nixpkgs.legacyPackages.${system};

      # An app whose backend asks for this app's intents through intents_module, and
      # answers the one this app asks for, for tests/intents.mjs. Not shipped.
      probe = logos-module-builder.lib.mkLogosQmlModule {
        src = ./tests/fixtures/intent-probe;
        configFile = ./tests/fixtures/intent-probe/metadata.json;
        flakeInputs = { inherit logos-module-builder logos-intents-module; };
      };

      # `nix run .#ui-tests` also opens the probe beside the app, every request opened at
      # once (there is no click in the probe's screen to wait for).
      withProbe = system: apps:
        let
          wrap = name: program: extra: "${(pkgsFor system).writeShellScript name ''
            exec ${program} ${extra} "$@"
          ''}";
        in apps // {
          ui-tests = {
            type = "app";
            program = wrap "blockchain-ui-tests" apps.ui-tests.program
              "--module ${probe.packages.${system}.install} --intents-attention immediate";
          };
        };

      # blockchain.bridge and blockchain.receive_address through intents_module: the
      # backend module takes deliveries (the glue refuses them all when the backend
      # class has no deliver()), and its own metadata.json, which intents_module reads,
      # provides both and uses lez.choose_deposit_account.
      intentProvider = system:
        let
          pkgs = pkgsFor system;
          lm = logos-module-builder.inputs.logos-module.packages.${system}.default;
          app = module.packages.${system}.default;
          ext = if pkgs.stdenv.hostPlatform.isDarwin then "dylib" else "so";
        in pkgs.runCommand "blockchain-ui-intent-provider" { nativeBuildInputs = [ pkgs.jq lm ]; } ''
          set -euo pipefail
          plugin=${app}/lib/blockchain_ui_backend_plugin.${ext}
          methods=$(lm methods "$plugin" --json | jq -c '[.[].name]')
          test "$methods" = '["view_endpoint","deliver"]' \
            || { echo "FAIL: the backend module's methods are $methods"; exit 1; }
          if grep -aq "has no QString deliver" "$plugin"; then
            echo "FAIL: BlockchainBackend has no deliver(), so every delivery is refused"; exit 1
          fi
          echo "PASS: the backend module hands deliveries to BlockchainBackend::deliver()"
          meta=${app}/lib/blockchain_ui_backend/metadata.json
          jq -e '[.provides[].intent] | contains(["blockchain.bridge", "blockchain.receive_address"])' "$meta" > /dev/null \
            || { echo "FAIL: the backend's metadata.json does not provide both intents"; exit 1; }
          jq -e '.provides | any(.intent == "blockchain.bridge" and .handoff == true)' "$meta" > /dev/null \
            || { echo "FAIL: blockchain.bridge is not a hand-off in the backend's metadata.json"; exit 1; }
          jq -e '.uses | any(.intent == "lez.choose_deposit_account")' "$meta" > /dev/null \
            || { echo "FAIL: the backend's metadata.json does not use lez.choose_deposit_account"; exit 1; }
          echo "PASS: the backend's metadata.json provides blockchain.bridge and blockchain.receive_address"
          touch $out
        '';

      # blockchain.receive_address's bookkeeping (src/PickBook.h) and what intents_module's
      # replies to the backend's own ask mean (src/intent_replies.h), without Qt or Basecamp.
      plainUnits = system:
        (pkgsFor system).runCommandCC "blockchain-ui-intent-units" { } ''
          $CXX -std=c++17 -Wall -Wextra -Werror -I${./src} ${./tests/pick_book_test.cpp} -o pick-book
          ./pick-book
          $CXX -std=c++17 -Wall -Wextra -Werror -I${./src} ${./tests/intent_replies_test.cpp} -o intent-replies
          ./intent-replies
          touch $out
        '';

      # BlockchainIntents end to end: deliveries, answers, the ask, the close and restarts,
      # against a fake intents_module (tests/intents).
      intentsTest = system:
        let pkgs = pkgsFor system;
        in pkgs.stdenv.mkDerivation {
          name = "blockchain-ui-intents-test";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./src ./tests/intents ];
          };
          nativeBuildInputs = [ pkgs.cmake pkgs.qt6.qtbase ];
          buildInputs = [ pkgs.qt6.qtbase ];
          dontWrapQtApps = true;
          cmakeDir = "../tests/intents";
          doCheck = true;
          checkPhase = "QT_QPA_PLATFORM=offscreen ./intents_test";
          installPhase = "touch $out";
        };

      # BlockModel through a Qt Remote Objects replica, as Basecamp shows it, opened while
      # blocks stream in (tests/block-model-replica).
      blockModelReplicaTest = system:
        let pkgs = pkgsFor system;
        in pkgs.stdenv.mkDerivation {
          name = "blockchain-ui-block-model-replica-test";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./src/BlockModel.h ./src/BlockModel.cpp ./tests/block-model-replica ];
          };
          nativeBuildInputs = [ pkgs.cmake pkgs.qt6.qtbase ];
          buildInputs = [ pkgs.qt6.qtbase pkgs.qt6.qtremoteobjects ];
          dontWrapQtApps = true;
          cmakeDir = "../tests/block-model-replica";
          doCheck = true;
          checkPhase = "./block_model_replica_test";
          installPhase = "touch $out";
        };

      # ClaimLedger's totals (tests/claim-ledger).
      claimLedgerTest = system:
        let pkgs = pkgsFor system;
        in pkgs.stdenv.mkDerivation {
          name = "blockchain-ui-claim-ledger-test";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./src/ClaimLedger.h ./src/ClaimLedger.cpp ./tests/claim-ledger ];
          };
          nativeBuildInputs = [ pkgs.cmake pkgs.qt6.qtbase ];
          buildInputs = [ pkgs.qt6.qtbase ];
          dontWrapQtApps = true;
          cmakeDir = "../tests/claim-ledger";
          doCheck = true;
          checkPhase = "./claim_ledger_test";
          installPhase = "touch $out";
        };

      # The amount fields' Units.js under Qt's own locale data (tests/units, #140).
      unitsTest = system:
        let
          pkgs = pkgsFor system;
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./src/qml/Units.js ./tests/units ];
          };
        in pkgs.runCommand "blockchain-ui-units-test" { } ''
          export HOME=$TMPDIR QT_QPA_PLATFORM=offscreen
          export QML_IMPORT_PATH=${pkgs.qt6.qtdeclarative}/${pkgs.qt6.qtbase.qtQmlPrefix}
          export QT_PLUGIN_PATH=${pkgs.qt6.qtbase}/${pkgs.qt6.qtbase.qtPluginPrefix}
          ${pkgs.qt6.qtdeclarative}/bin/qmltestrunner -input ${src}/tests/units/tst_units.qml
          touch $out
        '';

      # The view neither asks nor answers an intent: the backend does, through
      # intents_module. A positive control first, so a grep over a moved directory
      # can't pass by finding nothing.
      noViewIntents = system:
        (pkgsFor system).runCommand "blockchain-ui-no-view-intents" { } ''
          set -euo pipefail
          pat='onIntentRequested|logos\.(request|respond)[[:space:]]*\('
          printf 'logos.request("x", ({}), cb)\nlogos.respond(id, true, ({}), "")\nfunction onIntentRequested(a, b, c, d) {}\n' > bad.qml
          [ "$(grep -cE "$pat" bad.qml)" = 3 ] || { echo "FAIL: the check no longer detects a QML intent"; exit 1; }
          test -d ${./src/qml}
          # grep exits 0 on a match, 1 on none, and more on an error, which is no answer.
          rc=0; grep -rnE --include='*.qml' --include='*.js' "$pat" ${./src/qml} || rc=$?
          case $rc in
            0) echo "FAIL: the view asks or answers an intent above: do it in the backend, through intents_module"; exit 1 ;;
            1) echo "PASS: no intents in the view's QML" ;;
            *) echo "FAIL: grep failed (exit $rc), so the view was not checked"; exit 1 ;;
          esac
          touch $out
        '';
    in
    module // {
      packages = builtins.mapAttrs (system: packages:
        packages // { intent-probe = probe.packages.${system}.install; })
        (systemsOf module.packages);
      apps = builtins.mapAttrs (system: apps:
        if apps ? ui-tests then withProbe system apps else apps)
        (systemsOf module.apps);
      # `nix flake check`, on every system the module builds for: the plain C++ unit
      # tests (tests/run-unit.sh), the amount fields' Units.js, the intent checks and
      # BlockModel through a replica.
      checks = builtins.mapAttrs (system: _: (module.checks.${system} or { }) // {
          unit = (pkgsFor system).runCommandCC "blockchain_ui-unit-tests" { } ''
            bash ${./.}/tests/run-unit.sh
            touch $out
          '';
          units = unitsTest system;
          intent-provider = intentProvider system;
          intent-units = plainUnits system;
          intents = intentsTest system;
          block-model-replica = blockModelReplicaTest system;
          claim-ledger = claimLedgerTest system;
          no-view-intents = noViewIntents system;
        })
        (systemsOf module.packages);
    } // builtins.listToAttrs (map (name: { inherit name; value = systemsOf module.${name}; })
      (builtins.filter (name: module ? ${name}) [ "devShells" "configFor" ]));
}
