#!/usr/bin/env bash
# simurvan:lane arch
# The Hyprland config against the 0.57.2 Lua API stubs, with every theme
# rendered by the binary just built (tests/hypr_lua_check.py, SIMURVAN_BIN).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
[[ -x $BIN ]] || { echo "FAIL no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)"; exit 1; }
cd "$ROOT" && python3 tests/hypr_lua_check.py "$BIN"
