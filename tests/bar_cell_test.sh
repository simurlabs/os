#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the QML below is written with literal $
# How a bar cell answers (ADR 0256), driven by a real pointer: Qt's own
# qmltestrunner on the offscreen platform with the software scene graph
# (no compositor, no GPU) loads the shell's own BarCell, CellFace and
# BarTip, with stand-ins for the shell's services and for Quickshell's
# popup window, and moves, presses and clicks at a row of cells:
#
#   - a hover is a plain fill and nothing else, at once even with motion
#     on; leaving fades, calmly, to nothing;
#   - nothing a hover, a press or an open panel does changes a cell's size
#     or place (whole pixels), or touches the cell beside it;
#   - a cell is open (its tint, and no line: Saman, ADR 0367) exactly
#     while its panel is, only one at a time, only on the bar of the
#     panel's screen; a switch that is on is tinted; every way of closing
#     clears it;
#   - hover and open are one fill: no blink, no grey flick on the way out;
#   - a click on another cell hands the open panel over to it in one click;
#     a click on a cell with no panel closes the open one;
#   - a cell hidden, hidden half way through a fade, or made again draws
#     its state at once; a theme change mid-hover follows at once; a
#     finger's tap leaves no hover;
#   - a click never draws a line or a ring on the cell, at any moment of
#     its motion; a press gives a little and lets go;
#   - bar mode's choice looks exactly like a hover (the plain fill, no
#     ring), and one light at a time: a key that moves puts the pointer's
#     fill out, a real pointer move puts the keys' fill out (ADR 0346);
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
singleton Appearance 1.0 Appearance.qml
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; function glassy(c) { return c } }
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
    property int radiusSmall: 6
    property bool rounded: false
    property int radiusPill: 0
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
# ADR 0346: the one light's switch, word for word.
k = re.search(r"\n(    property bool keysShown: false\n.*?\n    function key\(event, letters\) \{\n.*?\n    \}\n)", s, re.S)
print(k.group(1) if k else "")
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
    // ADR 0282: the bar's edge, as a cell and its tip read it.
    property string barEdge: "bottom"
    property bool barVertical: false
    property int barThickness: 34
    property int barInward: 1
    function barGapX(gap) { return 0; }
    function barGapY(gap) { return -gap; }
    property bool launcherOpen: false
    property string debugHover: ""
    property string panelScreen: ""
    function toggleBarMode() { page = ""; barMode = !barMode; }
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
grep -q "function pointerMoved" "$work/imports/qs/services/Ui.qml" || { echo "FAIL Ui has the one light's switch (keysShown, pointerMoved, key)"; exit 1; }

# Quickshell's popup window as an item (the tip is drawn, not mapped).
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
PopupWindow 1.0 PopupWindow.qml
Edges 1.0 Edges.qml
EOF
cat >"$work/imports/Quickshell/Edges.qml" <<'EOF'
import QtQuick
QtObject { enum Edge { Top = 1, Bottom = 2, Left = 4, Right = 8 } }
EOF
cat >"$work/imports/Quickshell/Margins.qml" <<'EOF'
import QtQuick
QtObject { property real top: 0; property real left: 0 }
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
    height: 300

    Row {
        id: bar
        y: 120
        height: 34
        BarCell { id: wifi; page: "wifi"; letter: "W"; label: "Wi-Fi"; screenName: "S"; Text { text: "Wi-Fi name"; font.pixelSize: 13 } }
        BarCell { id: sound; page: "sound"; letter: "A"; label: "Sound"; screenName: "S"; Rectangle { width: 16.4; height: 16 } }
        BarCell { id: dnd; letter: "Z"; label: "Do not disturb"; property int runs: 0; property bool on: false; lit: on; onClicked: runs++; Rectangle { width: 16; height: 16 } }
    }
    // The same Wi-Fi cell on a second screen's bar.
    Row {
        id: other
        y: 220
        height: 34
        BarCell { id: wifi2; page: "wifi"; letter: "W"; label: "Wi-Fi"; screenName: "T"; Rectangle { width: 16; height: 16 } }
    }
    Component {
        id: made
        BarCell { page: "wifi"; letter: "W"; label: "Wi-Fi"; screenName: "S"; Rectangle { width: 16; height: 16 } }
    }

    SignalSpy { id: wifiWidth; target: wifi; signalName: "widthChanged" }
    SignalSpy { id: wifiImplicit; target: wifi; signalName: "implicitWidthChanged" }
    SignalSpy { id: soundX; target: sound; signalName: "xChanged" }
    SignalSpy { id: soundInk; target: sound; signalName: "inkChanged" }

    TestCase {
        name: "BarCell"
        when: windowShown

        function tint() { return Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.16); }
        function plain() { return Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.07); }
        function face(c) { return findChild(c, "cellFace"); }
        function tip(c) { return findChild(c, "barTip"); }
        // A real pointer always moves before it presses.
        function at(c) { mouseMove(c, c.width / 2, c.height / 2); }
        function click(c) { at(c); mouseClick(c, c.width / 2, c.height / 2); }
        function away() { mouseMove(host, 590, 10); }
        // Anything drawn on a cell's face beside its fill: a thin strip (a
        // line) or anything else (a ring). Saman: a click leaves none.
        function marks(c) {
            const out = [];
            const f = face(c);
            for (let i = 0; i < f.children.length; i++) {
                const k = f.children[i];
                if (k === f.plate || !k.visible || k.opacity === 0) continue;
                out.push(k.width <= 3 || k.height <= 3 ? "line" : "ring");
            }
            return out;
        }
        function quiet(c) {
            tryCompare(face(c).plate, "opacity", 0, 3000);
            tryCompare(face(c).press, "scale", 1, 3000);
        }
        // Every test starts from a quiet bar: what the last one left fades
        // out at its own pace first, then motion is off unless asked for.
        function init() {
            Ui.page = "";
            Ui.panelScreen = "";
            Ui.barMode = false;
            Ui.keysShown = false;
            Ui.debugHover = "";
            Theme.text = "#f2e8e2";
            Theme.dark = true;
            dnd.on = false;
            dnd.runs = 0;
            for (const c of [wifi, sound, dnd, wifi2]) { c.selected = false; c.visible = true; }
            away();
            for (const c of [wifi, sound, dnd, wifi2]) { quiet(c); tryCompare(tip(c), "shown", false, 3000); }
            tryCompare(Ui, "tipWarm", false, 3000);
            Theme.reducedMotion = true;
            for (const s of [wifiWidth, wifiImplicit, soundX, soundInk]) s.clear();
        }

        function test_a_hover_is_a_plain_fill_at_once_even_with_motion() {
            Theme.reducedMotion = false;
            at(wifi);
            compare(face(wifi).plate.opacity, 1, "the fill is there in the same frame");
            compare(face(wifi).plate.color, plain(), "a plain, neutral fill");
            compare(marks(wifi), [], "no line, no ring on hover");
            compare(wifi.ink, Theme.text, "the ink lifts at once");
            at(dnd);
            compare(face(dnd).plate.opacity, 1);
            compare(marks(dnd), []);
        }

        function test_leaving_fades_calmly_to_nothing() {
            Theme.reducedMotion = false;
            at(wifi);
            away();
            verify(face(wifi).plate.opacity > 0, "leaving is not a cut");
            tryCompare(face(wifi).plate, "opacity", 0, 3000);
            verify(!wifi.hovered);
        }

        function test_nothing_changes_size_or_touches_the_neighbour() {
            const w = wifi.width, h = wifi.height;
            verify(Number.isInteger(wifi.width) && Number.isInteger(sound.width) && Number.isInteger(sound.x) && Number.isInteger(dnd.x), "whole pixels: no seam at any scale");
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
            compare(face(wifi).plate.opacity, 1);
            compare(face(wifi).plate.color, tint(), "the accent tint");
            compare(marks(wifi), [], "an open cell is its tint only: no line (Saman)");
            compare(wifi.ink, Theme.accent);
            compare(open(), 1, "one cell open");
            Ui.page = "sound";
            verify(!wifi.lit && sound.lit);
            compare(marks(wifi), []);
            compare(marks(sound), []);
            compare(open(), 1, "still one cell open");
            dnd.on = true;
            compare(face(dnd).plate.opacity, 1, "a switch that is on is tinted");
            compare(marks(dnd), [], "and wears no line");
        }

        function test_every_way_of_closing_clears_the_cell() {
            const ways = [() => Ui.close(), () => { Ui.page = ""; }, () => Ui.toggleBarMode()];
            for (const shut of ways) {
                Ui.barMode = false;
                Ui.page = "wifi";
                compare(face(wifi).plate.opacity, 1);
                shut();
                verify(!wifi.lit);
                compare(face(wifi).plate.opacity, 0);
                compare(marks(wifi), []);
            }
        }

        function test_a_click_hands_the_panel_over() {
            Ui.page = "wifi";
            click(sound);
            compare(Ui.page, "sound", "one click from one panel to the next");
            compare(face(wifi).plate.opacity, 0);
            compare(face(sound).plate.opacity, 1);
            click(sound);
            compare(Ui.page, "", "the same cell closes it");
            compare(face(sound).plate.opacity, 1, "still under the pointer: the plain fill, no blink");
            compare(face(sound).plate.color, plain());
            Ui.page = "wifi";
            click(dnd);
            compare(dnd.runs, 1);
            compare(Ui.page, "", "a cell with no panel closes the open one");
        }

        function test_hover_and_open_are_one_fill() {
            Theme.reducedMotion = false;
            at(wifi);
            Ui.page = "wifi";
            compare(face(wifi).plate.opacity, 1);
            compare(face(wifi).plate.color, tint());
            Ui.page = "";
            compare(face(wifi).plate.opacity, 1, "hovered still: never a flick to nothing");
            compare(face(wifi).plate.color, plain());
            away();
            tryCompare(face(wifi).plate, "opacity", 0, 3000);
            Ui.page = "wifi";
            Ui.page = "";
            compare(face(wifi).plate.color, tint(), "fading out it keeps its tint, never turns grey");
            tryCompare(face(wifi).plate, "opacity", 0, 3000);
        }

        function test_only_the_bar_of_the_panels_screen_marks_it() {
            Ui.panelScreen = "S";
            Ui.page = "wifi";
            verify(wifi.lit);
            verify(!wifi2.lit, "the other screen's bar stays quiet");
            compare(face(wifi2).plate.opacity, 0);
            compare(marks(wifi2), []);
            Ui.panelScreen = "T";
            verify(!wifi.lit && wifi2.lit, "it follows the panel to the other screen");
        }

        function test_a_hidden_cell_never_keeps_a_hover() {
            at(wifi);
            compare(face(wifi).plate.opacity, 1);
            wifi.visible = false;
            verify(!wifi.hovered);
            compare(face(wifi).plate.opacity, 0);
            away();
            wifi.visible = true;
            verify(!wifi.hovered);
            compare(face(wifi).plate.opacity, 0, "shown again, it is quiet");
        }

        function test_hidden_half_way_through_a_fade_ends_it() {
            Theme.reducedMotion = false;
            at(sound);
            away();
            sound.visible = false;
            compare(face(sound).plate.opacity, 0, "no fade left half way");
            sound.visible = true;
            compare(face(sound).plate.opacity, 0);
        }

        function test_a_cell_made_again_draws_its_state_at_once() {
            Theme.reducedMotion = false;
            Ui.page = "wifi";
            const c = made.createObject(other);
            compare(face(c).plate.opacity, 1);
            compare(marks(c), []);
            Ui.page = "";
            c.destroy();
            wait(0);
            const d = made.createObject(other);
            compare(face(d).plate.opacity, 0);
            compare(marks(d), []);
            d.destroy();
            wait(0);
        }

        function test_a_theme_change_mid_hover_follows_at_once() {
            at(wifi);
            Theme.text = "#20242c";
            Theme.dark = false;
            compare(face(wifi).plate.color, Qt.rgba(0x20 / 255, 0x24 / 255, 0x2c / 255, 0.06));
            compare(face(wifi).plate.opacity, 1);
            compare(wifi.ink, Theme.text);
        }

        function test_a_finger_never_leaves_a_cell_lit() {
            touchEvent(dnd).press(0, dnd, dnd.width / 2, dnd.height / 2).commit();
            touchEvent(dnd).release(0, dnd, dnd.width / 2, dnd.height / 2).commit();
            compare(dnd.runs, 1, "a tap runs it");
            verify(!dnd.hovered, "no hover after a tap");
            compare(face(dnd).plate.opacity, 0);
            compare(face(dnd).press.scale, 1);
        }

        // Saman (ADR 0367): the line that showed on a cell when its icon
        // was clicked is gone, at every moment of the motion.
        function test_a_click_leaves_no_line_at_any_moment() {
            Theme.reducedMotion = false;
            at(wifi);
            mousePress(wifi, wifi.width / 2, wifi.height / 2);
            compare(marks(wifi), [], "pressed");
            mouseRelease(wifi, wifi.width / 2, wifi.height / 2);
            compare(Ui.page, "wifi");
            for (const ms of [0, 40, 120, 400]) {
                wait(ms);
                compare(marks(wifi), [], "open, " + ms + " ms after the click");
                compare(face(wifi).plate.opacity, 1);
            }
            click(wifi);
            compare(Ui.page, "");
            compare(marks(wifi), [], "closed again by its own click");
        }

        function test_a_press_gives_and_lets_go() {
            at(dnd);
            mousePress(dnd, dnd.width / 2, dnd.height / 2);
            compare(face(dnd).press.scale, 0.92);
            mouseRelease(dnd, dnd.width / 2, dnd.height / 2);
            compare(face(dnd).press.scale, 1);
        }

        // The menu's rule on the bar (ADR 0346, 0367): the keys' choice is
        // the pointer's look, the plain fill, with no ring.
        function test_bar_mode_choice_looks_exactly_like_hover() {
            at(wifi);
            // Copied as words: a colour read here would follow the cell.
            const hoverColor = String(face(wifi).plate.color), hoverInk = String(wifi.ink);
            away();
            Ui.barMode = true;
            Ui.keysShown = true;
            sound.selected = true;
            compare(face(sound).plate.opacity, 1);
            compare(String(face(sound).plate.color), hoverColor, "the hover's own fill");
            compare(String(sound.ink), hoverInk);
            compare(marks(sound), [], "no ring");
            Ui.barMode = false;
            compare(face(sound).plate.opacity, 0);
        }

        function test_one_light_on_the_bar() {
            at(wifi);
            compare(face(wifi).plate.opacity, 1);
            // A key that moves (Ui.key sets keysShown) takes the light.
            Ui.barMode = true;
            Ui.keysShown = true;
            sound.selected = true;
            verify(!wifi.hovered, "the pointer's cell goes dark when a key moves");
            compare(face(wifi).plate.opacity, 0);
            compare(face(sound).plate.opacity, 1);
            // A real pointer move hands it back.
            mouseMove(wifi, 4, 4);
            mouseMove(wifi, 8, 8);
            verify(!Ui.keysShown, "a real move on the bar puts the keys' light out");
            verify(wifi.hovered);
            compare(face(wifi).plate.opacity, 1);
            compare(face(sound).plate.opacity, 0, "and the keys' cell goes dark");
            Ui.barMode = false;
        }

        function test_tips_are_warm_once_one_has_shown() {
            at(wifi);
            compare(tip(wifi).shown, false, "the first tip waits a moment");
            tryCompare(tip(wifi), "shown", true, 3000);
            at(sound);
            compare(tip(wifi).shown, false);
            compare(tip(sound).shown, true, "the next tip shows at once");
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
