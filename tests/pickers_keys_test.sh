#!/usr/bin/env bash
# simurvan:lane arch
# The pickers by the keys (ADR 0342), driven by real key presses in the
# real Clipboard, Emoji and Symbols pages:
#  - with the search field of a picker holding the keys, Tab goes to the
#    next picker and Shift+Tab to the one before, round at the ends, with
#    or without Ctrl; the field never keeps Tab;
#  - Esc closes from each picker; Backspace in an empty search goes back,
#    with words it erases;
#  - Symbols: the arrows move, Enter types, Shift+Enter copies, and on a
#    short screen the chosen row scrolls into sight.
# The host holds PickerKeys, the window shortcuts the menu's card holds
# (shell/launcher/Launcher.qml): a search field would take Tab for its
# own focus chain, so the pickers' Tab is the window's first.
#
#   tests/pickers_keys_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "pickers_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/pickers-keys.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/imports/Quickshell"
cp -r "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
singleton Clipboard 1.0 Clipboard.qml
singleton Emoji 1.0 Emoji.qml
EOF
cat >"$work/imports/qs/services/Theme.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#e8794a"
    property color accentInk: "#1b1410"
    property color accentSoft: "#4a2e22"
    property color base: "#141110"
    property color surface: "#1f1a18"
    property color raised: "#2a2421"
    property color border: "#3a322e"
    property color text: "#f2e8e2"
    property color subtext: "#cbbcb3"
    property color muted: "#8f817a"
    property color warning: "#e0b04a"
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property color success: "#7fbf7a"
    property color glassHover: Qt.alpha(text, 0.07)
    property color glassPressed: Qt.alpha(text, 0.13)
    property color glassEdge: Qt.alpha(text, 0.12)
    property color cursorFill: Qt.alpha(accent, 0.14)
    property color cursorEdge: Qt.alpha(accent, 0.6)
    property int borderWidth: 1
    property int radiusSmall: 8
    property bool rounded: false
    property int radiusPill: 0
    property int radiusInner: 12
    property int motion: 0
    property int motionFast: 0
    property bool dark: true
    property bool reducedMotion: true
    property string font: "Inter"
}
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; function glassy(c) { return c } }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: false
    function key(event, letters) { const k = event.key; if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown].indexOf(k) >= 0 || letters === true && [Qt.Key_H, Qt.Key_J, Qt.Key_K, Qt.Key_L].indexOf(k) >= 0) keysShown = true; }
    function pointerMoved(p) {}
    property bool rightToLeft: false
    property bool launcherOpen: true
    property bool menuAlone: true
    property string menuPage: "clipboard"
}
EOF
cat >"$work/imports/qs/services/Clipboard.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var pins: []
    property bool paused: false
    property string kept: "Nothing kept yet"
    function rows(words) { return []; }
    function canOpen(it) { return false; }
    function copy(it) {}
    function paste(it) {}
    function open(it) {}
    function togglePin(id) {}
    function remove(id) {}
    function clear() {}
    function setPaused(p) { paused = p; }
}
EOF
cat >"$work/imports/qs/services/Emoji.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var items: []
    property var groups: []
    property var recent: []
    property int tone: 0
    property string status: "ready"
    property var typed: []
    property var copied: []
    function ensure() {}
    function setTone(t) { tone = t; }
    function type(it) {}
    function copy(it) {}
    function typeText(t) { typed = typed.concat([t]); }
    function copyText(t) { copied = copied.concat([t]); }
}
EOF
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
singleton Quickshell 1.0 Quickshell.qml
EOF
cat >"$work/imports/Quickshell/Quickshell.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function env(n) { return ""; } }
EOF

cat >"$work/tst_pickers_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"
import "file://$ROOT/shell/launcher/clipboard"
import "file://$ROOT/shell/launcher/emoji"
import "file://$ROOT/shell/launcher/symbols"
import "file://$ROOT/shell/services/MenuText.js" as MenuText

Item {
    id: host
    width: 900
    height: 620
    property int backs: 0

    // As the menu's card: the pickers' own keys, as Launcher.qml has them.
    PickerKeys {
        active: Ui.launcherOpen && Ui.menuAlone
    }
    Item {
        id: content
        anchors.fill: parent
        Loader {
            id: clipLoader
            width: parent.width
            active: Ui.menuPage === "clipboard"
            sourceComponent: ClipboardView {
                focus: true
                avail: 560
                onBack: host.backs++
                Component.onCompleted: focusField()
            }
        }
        Loader {
            id: emojiLoader
            width: parent.width
            active: Ui.menuPage === "emoji"
            sourceComponent: EmojiView {
                focus: true
                avail: 560
                onBack: host.backs++
                Component.onCompleted: focusField()
            }
        }
        Loader {
            id: symLoader
            width: parent.width
            active: Ui.menuPage === "symbols"
            property real avail: 560
            sourceComponent: SymbolsView {
                focus: true
                avail: symLoader.avail
                onBack: host.backs++
                Component.onCompleted: forceActiveFocus()
            }
        }
    }

    TestCase {
        name: "PickersKeys"
        when: windowShown

        function field() {
            const f = host.Window.activeFocusItem;
            return f && f.cursorPosition !== undefined ? f : null;
        }
        function openOn(page) {
            Ui.launcherOpen = true;
            Ui.menuPage = page;
            wait(0);
            tryVerify(() => host.Window.activeFocusItem !== null, 2000);
        }

        function test_1_tab_goes_round_the_pickers_from_the_search() {
            openOn("clipboard");
            verify(field() !== null, "Clipboard opens with its search holding the keys");
            keyClick(Qt.Key_Tab);
            compare(Ui.menuPage, "emoji", "Tab: Emoji");
            tryVerify(() => field() !== null, 2000, "Emoji's search has the keys");
            keyClick(Qt.Key_Tab);
            compare(Ui.menuPage, "symbols", "Tab: Symbols");
            keyClick(Qt.Key_Tab);
            compare(Ui.menuPage, "clipboard", "Tab: round to Clipboard");
            tryVerify(() => field() !== null, 2000);
            keyClick(Qt.Key_Backtab);
            compare(Ui.menuPage, "symbols", "Shift+Tab (Backtab): round back to Symbols");
            keyClick(Qt.Key_Tab, Qt.ShiftModifier);
            compare(Ui.menuPage, "emoji", "Shift+Tab: Emoji");
            keyClick(Qt.Key_Tab, Qt.ControlModifier);
            compare(Ui.menuPage, "symbols", "Ctrl+Tab: the next one too");
            keyClick(Qt.Key_Backtab, Qt.ControlModifier | Qt.ShiftModifier);
            compare(Ui.menuPage, "emoji", "Ctrl+Shift+Tab: the one before");
        }

        function test_2_esc_closes_backspace_goes_back() {
            for (const page of ["clipboard", "emoji", "symbols"]) {
                openOn(page);
                keyClick(Qt.Key_Escape);
                verify(!Ui.launcherOpen, page + ": Esc closes");
            }
            for (const page of ["clipboard", "emoji"]) {
                openOn(page);
                const was = host.backs;
                keyClick(Qt.Key_A);
                compare(field().text, "a", page + ": a letter types in the search");
                keyClick(Qt.Key_Backspace);
                compare(field().text, "", page + ": Backspace erases");
                compare(host.backs, was, page + ": and stays");
                keyClick(Qt.Key_Backspace);
                compare(host.backs, was + 1, page + ": Backspace with no words goes back");
            }
            openOn("symbols");
            const was = host.backs;
            keyClick(Qt.Key_Backspace);
            compare(host.backs, was + 1, "symbols: Backspace goes back");
        }

        function test_3_symbols_type_copy_and_scroll() {
            symLoader.avail = 220;
            openOn("symbols");
            const v = symLoader.item;
            verify(v !== null);
            Emoji.typed = [];
            Emoji.copied = [];
            keyClick(Qt.Key_Right);
            compare(v.i, 1, "Right: the next mark");
            keyClick(Qt.Key_Return);
            compare(Emoji.typed, [v.groups[0].items[1][0]], "Enter types it");
            keyClick(Qt.Key_Return, Qt.ShiftModifier);
            compare(Emoji.copied, [v.groups[0].items[1][0]], "Shift+Enter copies it");
            const flick = findChild(v, "symbolsFlick");
            verify(flick !== null, "the grid scrolls in its own space");
            compare(flick.contentY, 0);
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            compare(v.g, 3, "Down: the last row");
            // The reveal runs on the laid-out grid, and again whenever the
            // space or the grid's height settles later (a slow machine lays
            // the card and the fonts out after the keys: CI on #402).
            const row = findChild(v, "symbolsRow3");
            verify(row !== null);
            tryVerify(() => flick.contentY > 0 && row.y + row.height <= flick.contentY + flick.height + 0.5, 2000, "on a short screen the whole last row scrolls into sight");
            // The grid grows after the reveal (late fonts, late rows): the
            // chosen row stays in sight.
            const grew = flick.contentY;
            findChild(v, "symbolsRow0").height += 40;
            tryVerify(() => row.y + row.height <= flick.contentY + flick.height + 0.5 && flick.contentY > grew, 2000, "a grid that grows keeps the chosen row in sight");
            // The screen gets shorter with the row chosen: it stays in sight.
            symLoader.avail = 160;
            tryVerify(() => row.y + row.height <= flick.contentY + flick.height + 0.5, 2000, "a shorter screen keeps the chosen row in sight");
            keyClick(Qt.Key_Down);
            compare(v.g, 0, "Down from the last row: round to the first");
            tryCompare(flick, "contentY", 0, 2000, "and back to the top");
            symLoader.avail = 560;
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_pickers_keys.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "pickers_keys_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "pickers keys: passed"
