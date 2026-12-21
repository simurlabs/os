#!/usr/bin/env bash
# shellcheck disable=SC2016  # the QML below is written with literal $
# How a bar cell answers (ADR 0256), driven by a real pointer: Qt's own
# qmltestrunner on the offscreen platform with the software scene graph
# (no compositor, no GPU) loads the shell's own BarCell, CellFace and
# BarTip, with stand-ins for the shell's services and for Quickshell's
# popup window, and moves, presses and clicks at a row of cells:
#
#   - a hover answers at once (the wash and, on a cell with a panel, the
#     tick), even with motion on; leaving fades, calmly, to nothing;
#   - nothing a hover, a press or an open panel does changes a cell's size
#     or place, or touches the cell beside it;
#   - a cell shows its open state exactly while its panel is open, and only
#     one cell is open at a time;
#   - a click on another cell hands the open panel over to it in one click;
#     a click on a cell with no panel closes the open one;
#   - a press gives the content a little and lets it go;
#   - bar mode's choice wears the square accent ring, and only it;
#   - once one tip has shown, the next cell's shows at once, and a press
#     puts the tip away;
#   - a preview can draw a cell as hovered without a pointer.
#
# The code checks (animators only, no layer, no shader, no size animated)
# are in tests/menu_perf_test.sh.
#
#   tests/bar_cell_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; apt: qt6-declarative-dev-tools, qml6-module-qttest).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "bar_cell_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/bar-cell.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

# The shell's parts as `qs.components`, as the shell itself imports them.
mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/imports/Quickshell"
cp -r "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

# Stand-ins for the services a cell reads (KeysLogic.js, which the tip's
# keycaps read, is the shell's own).
cp "$ROOT/shell/services/KeysLogic.js" "$work/imports/qs/services/"
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Ui 1.0 Ui.qml
singleton Shortcuts 1.0 Shortcuts.qml
EOF
cat >"$work/imports/qs/services/Theme.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#f5bc7a"
    property color accentInk: "#1b1410"
    property color base: "#141110"
    property color surface: "#21171c"
    property color raised: "#2a1e24"
    property color border: "#3a322e"
    property color text: "#f2e8e2"
    property color subtext: "#cbbcb3"
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property int borderWidth: 1
    property bool reducedMotion: true
    property int motion: reducedMotion ? 0 : 160
    property int motionFast: reducedMotion ? 0 : 110
    property int curve: Easing.OutQuint
    property bool dark: true
    property string font: "Inter"
}
EOF
cat >"$work/imports/qs/services/Shortcuts.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function of(page) { return ["SUPER", "CTRL", page.charAt(0).toUpperCase()]; } }
EOF
# The Ui of services/Ui.qml, as much of it as a cell touches; the tip's
# warmth is the real one's, word for word.
python3 - "$ROOT/shell/services/Ui.qml" >"$work/warm.qml" <<'PY'
import re, sys
s = open(sys.argv[1]).read()
m = re.search(r"\n(    property bool tipWarm: false\n.*?Timer \{ id: tipCool;[^\n]*\n)", s, re.S)
print(m.group(1) if m else "")
PY
{
    cat <<'EOF'
pragma Singleton
import QtQuick
Item {
    id: root
    property string page: ""
    property bool barMode: false
    property bool barOnTop: false
    property bool launcherOpen: false
    property string debugHover: ""
    property var spans: ({})
    function setAnchor(page, screenName, x, width) { const s = Object.assign({}, spans); s[page] = width; spans = s; }
    function open(name) { page = name; barMode = false; }
    function toggle(name) { if (page === name) close(); else open(name); }
    function close() { page = ""; }
EOF
    cat "$work/warm.qml"
    echo "}"
} >"$work/imports/qs/services/Ui.qml"
grep -q "tipCool" "$work/imports/qs/services/Ui.qml" || { echo "FAIL Ui keeps the tips warm (tipWarm, tipCool)"; exit 1; }

# Quickshell's popup window as an item (the tip is drawn, not mapped).
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
PopupWindow 1.0 PopupWindow.qml
Edges 1.0 Edges.qml
EOF
cat >"$work/imports/Quickshell/Edges.qml" <<'EOF'
import QtQuick
QtObject { enum Edge { Top = 1, Bottom = 2 } }
EOF
cat >"$work/imports/Quickshell/Margins.qml" <<'EOF'
import QtQuick
QtObject { property real top: 0 }
EOF
cat >"$work/imports/Quickshell/Anchor.qml" <<'EOF'
import QtQuick
QtObject { property Item item; property int edges; property int gravity; property Margins margins: Margins {} }
EOF
cat >"$work/imports/Quickshell/PopupWindow.qml" <<'EOF'
import QtQuick
Item { property Anchor anchor: Anchor {} ; property color color }
EOF

cat >"$work/tst_bar_cell.qml" <<'EOF'
import QtQuick
import QtTest
import qs.components
import qs.services

Item {
    id: host
    width: 600
    height: 200

    Row {
        id: bar
        y: 120
        height: 34
        BarCell { id: wifi; page: "wifi"; letter: "W"; label: "Wi-Fi"; screenName: "S"; Rectangle { width: 16; height: 16 } }
        BarCell { id: sound; page: "sound"; letter: "A"; label: "Sound"; screenName: "S"; Rectangle { width: 16; height: 16 } }
        BarCell { id: dnd; letter: "Z"; label: "Do not disturb"; property int runs: 0; onClicked: runs++; Rectangle { width: 16; height: 16 } }
    }

    SignalSpy { id: wifiWidth; target: wifi; signalName: "widthChanged" }
    SignalSpy { id: wifiImplicit; target: wifi; signalName: "implicitWidthChanged" }
    SignalSpy { id: soundX; target: sound; signalName: "xChanged" }
    SignalSpy { id: soundInk; target: sound; signalName: "inkChanged" }

    TestCase {
        name: "BarCell"
        when: windowShown

        function face(c) { return findChild(c, "cellFace"); }
        function tip(c) { return findChild(c, "barTip"); }
        // A real pointer always moves before it presses.
        function at(c) { mouseMove(c, c.width / 2, c.height / 2); }
        function click(c) { at(c); mouseClick(c, c.width / 2, c.height / 2); }
        function away() { mouseMove(host, 590, 10); }
        // Every test starts from a quiet bar: what the last one left fades
        // out at its own pace first, then motion is off unless asked for.
        function init() {
            Ui.page = "";
            Ui.barMode = false;
            Ui.debugHover = "";
            for (const c of [wifi, sound, dnd]) c.selected = false;
            away();
            for (const c of [wifi, sound, dnd]) {
                for (const part of ["plate", "tick", "thread"]) tryCompare(face(c)[part], "opacity", 0, 3000);
                tryCompare(face(c).press, "scale", 1, 3000);
                tryCompare(tip(c), "shown", false, 3000);
            }
            tryCompare(Ui, "tipWarm", false, 3000);
            Theme.reducedMotion = true;
            for (const s of [wifiWidth, wifiImplicit, soundX, soundInk]) s.clear();
        }

        function test_a_hover_answers_at_once_even_with_motion() {
            Theme.reducedMotion = false;
            at(wifi);
            compare(face(wifi).plate.opacity, 1, "the wash is there in the same frame");
            compare(face(wifi).tick.opacity, 1, "a cell with a panel shows where it comes from");
            compare(wifi.ink, Theme.text, "the ink lifts at once");
            at(dnd);
            compare(face(dnd).plate.opacity, 1);
            compare(face(dnd).tick.opacity, 0, "a cell with no panel has no tick");
        }

        function test_leaving_fades_calmly_to_nothing() {
            Theme.reducedMotion = false;
            at(wifi);
            away();
            verify(face(wifi).plate.opacity > 0, "leaving is not a cut");
            tryCompare(face(wifi).plate, "opacity", 0, 3000);
            tryCompare(face(wifi).tick, "opacity", 0, 3000);
        }

        function test_nothing_changes_size_or_touches_the_neighbour() {
            const w = wifi.width, h = wifi.height;
            at(wifi);
            at(wifi);
            mousePress(wifi, wifi.width / 2, wifi.height / 2);
            mouseRelease(wifi, wifi.width / 2, wifi.height / 2);
            compare(Ui.page, "wifi");
            away();
            Ui.page = "";
            compare(wifi.width, w);
            compare(wifi.height, h);
            compare(wifiWidth.count, 0, "no width change");
            compare(wifiImplicit.count, 0, "no implicit width change");
            compare(soundX.count, 0, "the cell beside it never moves");
            compare(soundInk.count, 0, "the cell beside it is never touched");
            compare(face(sound).plate.opacity, 0);
        }

        function test_the_open_state_is_exactly_the_open_panel() {
            const open = () => [wifi, sound, dnd].filter(c => face(c).open).length;
            compare(open(), 0);
            Ui.page = "wifi";
            verify(wifi.lit);
            compare(face(wifi).thread.opacity, 1, "the thread is drawn");
            compare(face(wifi).plate.opacity, 1);
            compare(wifi.ink, Theme.accent);
            compare(open(), 1, "one cell open");
            Ui.page = "sound";
            verify(!wifi.lit && sound.lit);
            compare(face(wifi).thread.opacity, 0);
            compare(face(sound).thread.opacity, 1);
            compare(open(), 1, "still one cell open");
            Ui.page = "";
            compare(open(), 0);
            compare(face(sound).thread.opacity, 0);
            compare(face(sound).plate.opacity, 0);
        }

        function test_a_click_hands_the_panel_over() {
            Ui.page = "wifi";
            click(sound);
            compare(Ui.page, "sound", "one click from one panel to the next");
            click(sound);
            compare(Ui.page, "", "the same cell closes it");
            Ui.page = "wifi";
            click(dnd);
            compare(dnd.runs, 1);
            compare(Ui.page, "", "a cell with no panel closes the open one");
        }

        function test_the_tick_grows_into_the_thread() {
            Theme.reducedMotion = false;
            at(wifi);
            Ui.page = "wifi";
            verify(face(wifi).thread.scale < 1, "it starts as the tick");
            fuzzyCompare(face(wifi).thread.scale, face(wifi).tick.width / wifi.width, 0.05);
            tryCompare(face(wifi).thread, "scale", 1, 3000);
            tryCompare(face(wifi).tick, "opacity", 0, 3000);
        }

        function test_a_press_gives_and_lets_go() {
            at(dnd);
            mousePress(dnd, dnd.width / 2, dnd.height / 2);
            compare(face(dnd).press.scale, 0.92);
            mouseRelease(dnd, dnd.width / 2, dnd.height / 2);
            compare(face(dnd).press.scale, 1);
        }

        function test_bar_mode_rings_only_its_choice() {
            Ui.barMode = true;
            sound.selected = true;
            verify(face(sound).ring.visible);
            compare(face(sound).plate.opacity, 1);
            compare(sound.ink, Theme.text);
            verify(!face(wifi).ring.visible);
            Ui.barMode = false;
            verify(!face(sound).ring.visible);
            compare(face(sound).plate.opacity, 0);
        }

        function test_tips_are_warm_once_one_has_shown() {
            at(wifi);
            compare(tip(wifi).shown, false, "the first tip waits a moment");
            tryCompare(tip(wifi), "shown", true, 3000);
            at(sound);
            compare(tip(wifi).shown, false);
            compare(tip(sound).shown, true, "the next tip shows at once");
            at(sound);
            mousePress(sound, sound.width / 2, sound.height / 2);
            compare(tip(sound).shown, false, "a press puts it away");
            mouseRelease(sound, sound.width / 2, sound.height / 2);
            Ui.page = "";
            compare(tip(sound).shown, false, "and it stays away until the pointer comes back");
        }

        function test_a_preview_hovers_a_cell_by_its_letter() {
            Ui.debugHover = "A";
            compare(face(sound).plate.opacity, 1);
            compare(face(wifi).plate.opacity, 0);
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_bar_cell.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "bar_cell_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "bar cells: passed"
