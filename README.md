# logos-blockchain-ui

A QML + C++ backend UI module for the [Logos](https://logos.co) platform that provides a graphical interface to control and monitor the Logos blockchain node.

Built with [`logos-module-builder`](https://github.com/logos-co/logos-module-builder) using the `mkLogosQmlModule` pattern (QML frontend + C++ backend with Qt Remote Objects).

## Features

- Start/Stop blockchain node
- Configure node parameters (config path, deployment)
- Check wallet balances
- Monitor node status and information
- Account management

## Standalone App Quickstart

1. Build and run the app:

```bash
nix run
```

2. Generate a new config using initial peers from the live testnet. See the [⚙️ Initialize Your Node](https://github.com/logos-blockchain/logos-blockchain/releases/latest#-initialize-your-node) section of the latest release notes
> Note that what's shown in the release document is a CLI command.
> For the UI's "Initial peers" field, strip everything but the peer addresses themselves (no quotes, brackets, or commas) and paste one per line.
> 
> Like so:
> ```text
> /ip4/203.0.113.10/udp/3000/quic-v1/p2p/12D3KooWh82pJGF9p7kpzb6eU326EFZf2cDnimbTFVeJtx1qtBmU
> /ip4/203.0.113.10/udp/3001/quic-v1/p2p/12D3KooWNJAEqN76R7PwPfHt3oWb8R6cKvhgyxQdDn53jFrK6wFx
> /ip4/203.0.113.10/udp/3002/quic-v1/p2p/12D3KooW7RJWhvQBQPEjJmki5fhBboGBWRJhmcFkMvrr4Fu3tMSJ
> /ip4/203.0.113.10/udp/3003/quic-v1/p2p/12D3KooW5EdynMEiYSyiWAH9GpcbHpeUzeSQF9ZY6q4x8AhBskUf
> ```

3. Start the node and let it sync. Track progress:

```bash
watch -n1 'curl -s localhost:8080/cryptarchia/info'
```

Compare the `height` with the [block explorer](https://testnet.blockchain.logos.co/web/explorer/).

4. Request funds from the [faucet](https://testnet.blockchain.logos.co/web/faucet/) — copy one of the keys from the UI and paste it there.

5. Once synced, refresh your balance to see your funds.

Leaving the node running for ~3.5 hours allows your tokens to age and become eligible for consensus participation (automatic).

For a video walkthrough, see this [recording](https://drive.google.com/file/d/1hw6rQZnuka3Y_JBpUz0WyLXglTSPiZEc/view?usp=drive_link).

## How to Run

### Standalone (recommended for development)

```bash
# Run directly
nix run

# With local workspace overrides
nix run --override-input liblogos_blockchain_module path:../logos-blockchain-module \
        --override-input liblogos_blockchain_module/logos-module-builder path:../logos-module-builder
```

### In Basecamp

```bash
# Build LGX
nix build .#lgx

# Install into Basecamp's plugin directory
lgpm --ui-plugins-dir ~/Library/Application\ Support/Logos/LogosBasecampDev/plugins \
     install --file result/*.lgx
```

Or from the workspace:

```bash
ws bundle logos-blockchain-ui --auto-local
```

### Build Targets

```bash
nix build            # default — combined plugin + QML output
nix build .#lgx      # .lgx package for distribution
nix build .#install  # lgpm-installed output (modules/ + plugins/)
nix run              # standalone app with blockchain module
nix develop          # enter development shell
```

## Module Structure

```
logos-blockchain-ui/
├── flake.nix                       # mkLogosQmlModule
├── metadata.json                   # Module config (ui_qml type)
├── CMakeLists.txt                  # logos_module() macro
└── src/
    ├── BlockchainBackend.rep       # RemoteObject interface
    ├── BlockchainBackend.h/cpp     # Business logic, run as the core module blockchain_ui_backend
    ├── BlockchainIntents.h/cpp     # The intents it answers and asks, through intents_module
    ├── LezTarget.h/cpp             # Checks a LEZ account another app names (deposit code, channel)
    ├── PickBook.h                  # blockchain.receive_address waiting for the person
    ├── AccountsModel.h/cpp         # QAbstractListModel for accounts
    ├── LogModel.h/cpp              # QAbstractListModel for logs
    └── qml/
        └── BlockchainView.qml     # QML frontend (+ sub-views)
```

## Intents

The app answers and asks other apps only through `intents_module`, from its backend
(`blockchain_ui_backend`, `src/BlockchainIntents.h`); the view shows what the backend holds and
neither asks nor answers itself. `metadata.json` declares them; the builder copies them into the
backend's own `metadata.json`, which `intents_module` reads.

| Intent | Direction | What the requester gets back |
|---|---|---|
| `blockchain.bridge` | provided, a hand-off | Answered on arrival. `ok` (data `{}`): the Bridge page is open with the LEZ account as the recipient, named by the asking app; nothing is sent until the person reviews and confirms there. `bad_request`: the params aren't a LEZ account this build can deposit into (no deposit code LEZ credits, or a `channel_id` other than this build's `lez_channel_id`); the page says why. |
| `blockchain.receive_address` | provided | Waits for the person to pick one of this wallet's accounts in a dialog naming the asking app: `{ "address": "<64 hex>", "label": "<the wallet's name for it>" }`. `cancelled` when they close it, when a newer request takes the dialog over, or when the app closes. One left unanswered is dropped when `intents_module` gives up on it (10 minutes). |
| `lez.choose_deposit_account` | used, from Bridge's "Choose LEZ account" | The account is checked as a `blockchain.bridge` request is, and fills To. |

Params and answers for a LEZ account: `{ account_id, account_id_hex, key_commitment_hex,
deposit_code, channel_id?, sequencer?, label? }`. Only `deposit_code` (base58 of LEZ's
`DepositMetadata`) decides where tokens go; the channel is always this build's.

Release providers and requesters together: the LEZ App (`lez_wallet_ui`) asks
`blockchain.bridge` and `blockchain.receive_address` and answers `lez.choose_deposit_account`,
from its backend too. A version of it that still asks from its view reaches nobody here.

## Configuration

### Blockchain Node Configuration

- **Via UI**: Enter the config path in the "Config Path" field
- **Via Environment Variable**: Set `LB_CONFIG_PATH` to your configuration file path

### QML Hot Reload

During development, set the environment variable to load QML from disk:

```bash
export BLOCKCHAIN_UI_QML_PATH=/path/to/logos-blockchain-ui/src/qml
```

## Dependencies

| Dependency | Purpose |
|---|---|
| Qt6 Core, Gui, RemoteObjects, Declarative | UI framework + IPC |
| [`logos-module-builder`](https://github.com/logos-co/logos-module-builder) | Build system (mkLogosQmlModule) |
| [`logos-blockchain-module`](https://github.com/logos-blockchain/logos-blockchain-module) | Blockchain backend module |

## Related Repositories

| Repository | Role |
|---|---|
| [`logos-blockchain-module`](https://github.com/logos-blockchain/logos-blockchain-module) | Blockchain backend — this UI's required dependency |
| [`logos-module-builder`](https://github.com/logos-co/logos-module-builder) | Module build system |
| [`logos-liblogos`](https://github.com/logos-co/logos-liblogos) | Logos Core platform |
