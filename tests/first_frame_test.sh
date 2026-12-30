#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the greps look for the files' literal text
# The desktop's handoff steps "island" and "rail" (ADR 0074) are counted
# when their windows have drawn, not when they are made (audit UI-14).
# shell/components/FirstFrame.qml, which both use, run by Qt itself:
# qmltestrunner on the offscreen platform with Qt Quick's software
# renderer (no compositor, no GPU):
#   - in a window, it says drawn() once, after the window swapped a frame,
#     and never again at later frames;
#   - made in no window, it says nothing (a window made but not drawn),
#     not even when another window draws; put in one, it says drawn() once
#     that window has drawn.
# And the wiring: the island and the rail count through it, never at
# Component.onCompleted.
#
#   tests/first_frame_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; apt: qt6-declarative-dev-tools, qml6-module-qttest,
# qml6-module-qtquick). CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "first_frame_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/first-frame.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

cat >"$work/tst_first_frame.qml" <<EOF
import QtQuick
import QtTest
import "file://$ROOT/shell/components"

Rectangle {
    id: host
    width: 320
    height: 200
    color: "black"
    property int drawnCount: 0
    property int laterCount: 0
    FirstFrame { onDrawn: host.drawnCount++ }
    Component { id: later; FirstFrame { onDrawn: host.laterCount++ } }

    TestCase {
        name: "FirstFrame"
        when: windowShown
        function frame(c) {
            host.color = c;
            waitForRendering(host);
            wait(50);
        }
        function test_1_once_its_window_has_drawn() {
            tryCompare(host, "drawnCount", 1, 2000);
            frame("white");
            frame("red");
            compare(host.drawnCount, 1, "said once, not at every frame");
        }
        function test_2_never_when_only_made() {
            const f = later.createObject(null);
            wait(200);
            compare(host.laterCount, 0, "made, in no window: nothing drawn, nothing said");
            frame("blue");
            compare(host.laterCount, 0, "another window's frame is not its own");
            f.parent = host;
            frame("green");
            tryCompare(host, "laterCount", 1, 2000);
            frame("white");
            compare(host.laterCount, 1, "once");
            f.destroy();
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -input "$work/tst_first_frame.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|Totals)|Loc:|Actual|Expected' "$work/out"
check "FirstFrame under Qt (qmltestrunner exit $rc)" test "$rc" -eq 0

B=$ROOT/shell/bar
for w in island:Bar rail:Rail; do
    step=${w%%:*} f=$B/${w#*:}.qml
    check "UI-14: the $step is counted when its window has drawn" \
        grep -qF "FirstFrame { onDrawn: Ui.handoffScreen(\"$step\") }" "$f"
    check "UI-14: ... never when its window is made" \
        bash -c '! grep -qF "Component.onCompleted: Ui.handoffScreen(" "$1"' _ "$f"
done

echo "first frame: $PASS passed, $FAIL failed"
((FAIL == 0))
