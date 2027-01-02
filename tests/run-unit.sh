#!/usr/bin/env bash
# Unit tests for the plain C++ helpers (no Qt). Builds into $TMPDIR (default /tmp), not the
# tree. Also run by `nix flake check` (checks.<system>.unit in flake.nix).
set -eu
cd "$(dirname "$0")/.."
out=${TMPDIR:-/tmp}/combine_plan_test
c++ -std=c++20 -Wall -Wextra -Werror -Isrc tests/combine_plan_test.cpp -o "$out"
"$out"
