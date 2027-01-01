#!/usr/bin/env bash
# The live speed check's gate (ADR 0265), read from the file that runs it
# (tests/shell_live_speed_test.sh) and from the workflow: on a pull request
# a time over its limit warns and never blocks; anywhere else (main, a push)
# it fails the run, so a slower main still holds back packages. The QML
# errors it saw fail every run. No step of the workflow fails quietly.
# ADR 0407: each room's open to first frame (the menu, the Themes room, the
# wallpaper changer) is said on every run, a pass too, as a notice the test
# runner replays on the pull request; a run that measured no room fails.
# shellcheck disable=SC2016  # literal $ in the bash -c checks
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}

# The file run for real, beside stand-ins for the two live runs and the
# binary: what it says and its exit status.
room_fails=0
room() { # room NAME CMD...
    local name=$1
    shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; room_fails=$((room_fails + 1)); fi
}
w=$(mktemp -d)
trap 'rm -rf -- "$w"' EXIT
mkdir -p "$w/tests"
cp -- "$ROOT/tests/shell_live_speed_test.sh" "$w/tests/"
printf '#!/bin/sh\nexit 0\n' >"$w/simurvan"
printf '#!/bin/sh\nexit 0\n' >"$w/tests/bar_start_test.sh"
chmod +x "$w/simurvan"
# stand MENU-EXIT ROOMS: the menu's live run exits MENU-EXIT, having
# written no QML error and, unless ROOMS is empty, ROOMS as its rooms.
stand() {
    cat >"$w/tests/menu_perf_test.sh" <<SH
: >"\$MENU_PERF_QML_ERRORS"
[ -z "$2" ] || printf '%b' "$2" >"\$MENU_PERF_ROOMS"
exit $1
SH
}
speed() { env -u GITHUB_EVENT_NAME GITHUB_EVENT_NAME="${1:-}" SIMURVAN_BIN="$w/simurvan" bash "$w/tests/shell_live_speed_test.sh" 2>&1; }
ROOMS='menu 20 41 57\nthemes 10 48 62\nwallpapers 10 52 70\n'
stand 0 "$ROOMS"
out=$(speed)
room "a pass says each room's median and tail" bash -c 'grep -qxF "speed: the menu: open to first frame p50 41 ms, p95 57 ms over 20 opens" <<<"$1" &&
grep -qxF "speed: the Themes room: open to first frame p50 48 ms, p95 62 ms over 10 opens" <<<"$1" &&
grep -qxF "speed: the wallpaper changer: open to first frame p50 52 ms, p95 70 ms over 10 opens" <<<"$1"' _ "$out"
room "... and one notice with all three, which the runner replays on a pass" grep -qxF "::notice title=Open to first frame::the menu p50 41 ms, p95 57 ms (20 opens); the Themes room p50 48 ms, p95 62 ms (10 opens); the wallpaper changer p50 52 ms, p95 70 ms (10 opens)" <<<"$out"
room "... and passes" bash -c 'grep -qxF "ok   the menu and the bar within their speed limits" <<<"$1"' _ "$out"
stand 1 "$ROOMS"
out=$(speed pull_request)
room "a slow pull request still says the numbers, and warns" bash -c 'grep -qF "::notice title=Open to first frame::the menu p50 41 ms" <<<"$1" && grep -qF "::warning title=Menu, panel and bar speed::" <<<"$1"' _ "$out"
stand 0 'menu 20 41 57\nthemes 0 -1 -1\n'
out=$(speed)
room "a room that drew nothing is said so" grep -qxF "speed: the Themes room: no frame drawn" <<<"$out"
stand 0 ''
out=$(speed)
room "a run that measured no room fails" bash -c 'grep -qxF "FAIL the menu'"'"'s live run measured no room" <<<"$1"' _ "$out"
room "... by its exit status" bash -c '! env -u GITHUB_EVENT_NAME SIMURVAN_BIN="$1/simurvan" bash "$1/tests/shell_live_speed_test.sh" >/dev/null 2>&1' _ "$w"

python3 - "$ROOT" "$room_fails" <<'PY'
import os, sys
root = sys.argv[1]
room_fails = int(sys.argv[2])
ci = open(os.path.join(root, ".github/workflows/ci.yml")).read()
st = open(os.path.join(root, "tests/shell_live_speed_test.sh")).read()
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)
ok("the speed is timed alone, on Arch", "# simurvan:lane arch\n# simurvan:exclusive\n" in st)
ok("both live runs always run, a slow one recorded", st.count("|| slow=1") == 2)
ok("a slow run only warns on a pull request",
   '[[ ${GITHUB_EVENT_NAME:-} == pull_request ]]' in st and "::warning title=Menu, panel and bar speed::" in st)
ok("anywhere else a slow run fails",
   'echo "FAIL the menu\'s or the bar\'s speed is over its limit (ADR 0245, 0333)"; fails=1' in st)
ok("the QML errors fail every run", 'echo "FAIL QML errors while the menu and the panels opened"; fails=1' in st)
ok("the file's verdict is its exit status", st.rstrip().endswith('exit "$fails"'))
ok("no step of the workflow fails quietly", "continue-on-error" not in ci)
ok("the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0265-the-live-speed-check-warns-on-pull-requests.md"))
   and "0265-the-live-speed-check-warns-on-pull-requests.md" in open(os.path.join(root, "docs/adr/README.md")).read())
ok("the menu's live run measures the wallpaper changer by the Themes room's rule (ADR 0407)",
   'measure wallpapers wallpapers 10 wallpapers' in open(os.path.join(root, "tests/menu_perf_test.sh")).read())
ok("the record is written and indexed (ADR 0407)",
   os.path.exists(os.path.join(root, "docs/adr/0407-every-room-says-its-speed.md"))
   and "0407-every-room-says-its-speed.md" in open(os.path.join(root, "docs/adr/README.md")).read())
print("ci live speed gate: %d passed, %d failed" % (passed[0], len(fails) + room_fails))
sys.exit(1 if fails or room_fails else 0)
PY
