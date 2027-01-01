#!/usr/bin/env bash
# simurvan:lane arch
# simurvan:exclusive
# The menu's and the bar's speed in a headless compositor, through the
# binary just built (SIMURVAN_BIN), alone on the machine (it times things):
#  - ADR 0245: the real menu opened 20 times, the time to its first frame
#    against the software baseline, memory growth;
#  - ADR 0333: the bar's start, from the shell's start to its first frame.
# ADR 0265: on a pull request (GITHUB_EVENT_NAME=pull_request) a time over
# its limit only warns (a shared runner's noise moved it past its limit with
# no change to the menu or the panels); anywhere else, main included, it
# fails, and so still holds back packages. Both always run.
# ADR 0359: the QML errors the live run saw are a fact, not a time, so they
# fail a pull request too (a missing Wi-Fi widget reached main that way). No
# record of them means the run never got as far as looking: a failure.
# ADR 0407: each room's open to first frame (the menu, the Themes room, the
# wallpaper changer), its median and its tail, is said on every run, a pass
# too: a line each, and one notice the test runner replays on the pull
# request. A run that measured no room never got that far: a failure.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
[[ -x $BIN ]] || { echo "FAIL no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
errors=$work/menu-qml-errors.txt
rooms=$work/menu-rooms.txt

slow=0
MENU_PERF_ROOMS=$rooms MENU_PERF_QML_ERRORS=$errors MENU_PERF_LIVE=1 bash "$ROOT/tests/menu_perf_test.sh" "$BIN" || slow=1
BAR_START_LIVE=1 BAR_START_TIME_ONLY=1 bash "$ROOT/tests/bar_start_test.sh" "$BIN" || slow=1

fails=0
if [[ ! -f $errors ]]; then
    echo "FAIL the menu's live run never reached its QML error check"; fails=1
elif [[ -s $errors ]]; then
    cat "$errors"; echo "FAIL QML errors while the menu and the panels opened"; fails=1
else
    echo "ok   no QML errors while the menu and the panels opened"
fi
if [[ -s $rooms ]]; then
    said=()
    while read -r room n p50 p95; do
        case $room in
            menu) label="the menu" ;;
            themes) label="the Themes room" ;;
            wallpapers) label="the wallpaper changer" ;;
            *) label=$room ;;
        esac
        if [[ $n =~ ^[1-9][0-9]*$ ]]; then
            echo "speed: $label: open to first frame p50 $p50 ms, p95 $p95 ms over $n opens"
            said+=("$label p50 $p50 ms, p95 $p95 ms ($n opens)")
        else
            echo "speed: $label: no frame drawn"
            said+=("$label: no frame drawn")
        fi
    done <"$rooms"
    line=$(printf '; %s' "${said[@]}")
    echo "::notice title=Open to first frame::${line#; }"
else
    echo "FAIL the menu's live run measured no room"; fails=1
fi
if ((slow)); then
    if [[ ${GITHUB_EVENT_NAME:-} == pull_request ]]; then
        echo "::warning title=Menu, panel and bar speed::The live speed check is over its limit on this pull request (shell_live_speed_test.sh). It does not block a merge (ADR 0265); on main it fails the run."
    else
        echo "FAIL the menu's or the bar's speed is over its limit (ADR 0245, 0333)"; fails=1
    fi
else
    echo "ok   the menu and the bar within their speed limits"
fi
exit "$fails"
