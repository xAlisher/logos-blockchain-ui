#!/usr/bin/env bash
# Records the commit this build comes from in src/qml/BuildStamp.js, for the testnet
# info line. Run before `nix build`; `git checkout HEAD -- src/qml/BuildStamp.js` afterwards.
set -eu
cd "$(dirname "$0")/.."
commit=$(git rev-parse --short HEAD)
git diff --quiet HEAD -- . ':!src/qml/BuildStamp.js' || commit="$commit+dirty"
source=${1:-dev}
cat > src/qml/BuildStamp.js <<JS
.pragma library
// Written by scripts/stamp-build.sh; do not commit this version.
var COMMIT = "$commit"
var SOURCE = "$source"
JS
echo "stamped $commit ($source)"
