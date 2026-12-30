#!/usr/bin/env bash
# simurvan:lane arch
# The real shell in a headless compositor, through the binary just built
# (SIMURVAN_BIN): counts and orders, not times, so each fails a pull request
# too.
#  - ADR 0014: the login screen loads without QML errors and draws; the
#    picture is kept (SHELL_LIVE_OUT, the working directory by default).
#  - ADR 0312: opening the menu starts no program, 50 opens under strace.
#  - ADR 0332: the shell left alone starts no program, 35 s under strace on
#    a bus of its own with a project open.
#  - ADR 0333: on every start the bar draws first (its time is in
#    shell_live_speed_test.sh).
#  - ADR 0359: every panel page built as the panel builds it, in a headless
#    sway, three starts: each Ready, no "is not a type".
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
[[ -x $BIN ]] || { echo "FAIL no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)"; exit 1; }
out=${SHELL_LIVE_OUT:-$PWD}
mkdir -p "$out"
fails=0
part() { # part <name> <cmd...>
    local name=$1
    shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
part "the login screen draws (greeter_shot.sh)" bash "$ROOT/tests/greeter_shot.sh" "$BIN" "$out/greeter.png"
part "the menu starts no program on open (ADR 0312)" env MENU_PERF_EXEC=1 MENU_PERF_TIMED=0 bash "$ROOT/tests/menu_perf_test.sh" "$BIN"
part "the shell left alone starts nothing (ADR 0332)" env SHELL_IDLE_LIVE=1 bash "$ROOT/tests/shell_idle_test.sh" "$BIN"
part "the bar first, on every start (ADR 0333)" env BAR_START_LIVE=1 BAR_START_ORDER_ONLY=1 bash "$ROOT/tests/bar_start_test.sh" "$BIN"
part "every panel page finds its own widgets (ADR 0359)" env SECTION_TYPES_LIVE=1 bash "$ROOT/tests/shell_section_types_test.sh"
echo "shell live: $fails failed"
((fails == 0))
