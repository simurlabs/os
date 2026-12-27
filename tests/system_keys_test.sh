#!/usr/bin/env bash
# System's grid by the keys (ADR 0340), real key presses in the real
# SystemView, BarView and SysListView:
#  - each section is a column: Down and Up walk it, round at its ends;
#    Right and Left go to the next column on the same row (a shorter
#    column's last tile, the row kept), round at the ends;
#  - Enter opens a page of the card (Bar, Security, Updates, Fix a
#    problem) or the menu's action by its id;
#  - a letter goes to the search, and the words to the menu's search;
#  - Backspace goes back, Esc closes the menu (ADR 0342);
#  - Bar: the arrows move the bar, R puts its icons back in order;
#  - the short lists: Down and Enter run the menu's action.
#
#   tests/system_keys_test.sh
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
[[ -n $RUNNER ]] || { echo "system_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/system-keys.XXXXXX")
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

cp "$ROOT/shell/services/KeysLogic.js" "$work/imports/qs/services/"
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
singleton Status 1.0 Status.qml
singleton Keyboard 1.0 Keyboard.qml
singleton Menu 1.0 Menu.qml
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
QtObject { property real textScale: 1; property var choice: ({ theme: "night" }) }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: false
    property bool rightToLeft: false
    property bool launcherOpen: true
    property string menuPage: "settings"
    property string barEdge: "bottom"
    property int resets: 0
    function setBarEdge(e) { barEdge = e; }
    function resetBarOrder() { resets++; }
}
EOF
cat >"$work/imports/qs/services/Status.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property string wifiSsid: "Home"; property var powerProfile: "balanced"; property var dnd: false }
EOF
cat >"$work/imports/qs/services/Keyboard.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property var layouts: ["us", "ir"]; function titleOf(l) { return l === "us" ? "English" : "Persian"; } }
EOF
cat >"$work/imports/qs/services/Menu.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var opened: []
    property var items: [
        { id: "sys:wifi-restart", title: "Restart Wi-Fi", icon: "wifi" },
        { id: "sys:bluetooth-restart", title: "Restart Bluetooth", icon: "bluetooth" },
        { id: "sys:sound-restart", title: "Restart sound", icon: "volume" },
        { id: "sys:shell-restart", title: "Restart desktop shell", icon: "refresh" },
        { id: "sys:doctor", title: "Health check", icon: "heart" }
    ]
    function openId(id) { opened = opened.concat([id]); }
    function open(it) { opened = opened.concat([it.id]); }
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

cat >"$work/tst_system_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"

Item {
    id: host
    width: 980
    height: 640
    property int backs: 0
    property var searched: []
    Loader {
        id: sysLoader
        width: 900
        active: Ui.menuPage === "settings"
        sourceComponent: SystemView {
            focus: true
            onBack: host.backs++
            onSearch: words => host.searched = host.searched.concat([words])
            Component.onCompleted: forceActiveFocus()
        }
    }
    Loader {
        id: barLoader
        width: 900
        active: Ui.menuPage === "bar"
        sourceComponent: BarView {
            focus: true
            onBack: Ui.menuPage = "settings"
            Component.onCompleted: forceActiveFocus()
        }
    }
    Loader {
        id: listLoader
        width: 900
        active: Ui.menuPage.startsWith("syslist:")
        sourceComponent: SysListView {
            focus: true
            list: Ui.menuPage.slice(8)
            onBack: Ui.menuPage = "settings"
            Component.onCompleted: forceActiveFocus()
        }
    }

    TestCase {
        name: "SystemKeys"
        when: windowShown
        function tile(v) {
            const f = v.flat[v.at];
            return v.sections[f.s].tiles[f.i];
        }
        function openSystem() {
            Ui.launcherOpen = true;
            Ui.menuPage = "settings";
            tryVerify(() => sysLoader.item !== null && sysLoader.item.activeFocus, 2000);
            return sysLoader.item;
        }

        function test_1_each_section_is_a_column() {
            const v = openSystem();
            v.at = 0;
            v.keepRow = -1;
            compare(tile(v).id, "panel:wifi", "the first tile is chosen");
            keyClick(Qt.Key_Down);
            compare(tile(v).id, "panel:bluetooth", "Down: the next in the column");
            keyClick(Qt.Key_Up);
            keyClick(Qt.Key_Up);
            compare(tile(v).id, "panel:display", "Up from the top: round to the column's last");
            keyClick(Qt.Key_Right);
            compare(tile(v).id, "shell:themes", "Right into a shorter column: its last tile");
            keyClick(Qt.Key_Right);
            compare(tile(v).id, "panel:keys", "Right: the next column");
            keyClick(Qt.Key_Right);
            compare(tile(v).id, "page:syslist:security", "the row kept through shorter columns");
            keyClick(Qt.Key_Right);
            compare(tile(v).id, "page:syslist:fix", "Care: its last");
            keyClick(Qt.Key_Right);
            compare(tile(v).id, "panel:display", "Right from the last column: round to the first");
            keyClick(Qt.Key_Left);
            compare(tile(v).id, "page:syslist:fix", "Left from the first: round to the last");
            keyClick(Qt.Key_Down);
            compare(tile(v).id, "page:syslist:updates", "Down from the column's last: round to its top");
        }

        function test_2_enter_opens_a_page_or_an_action() {
            let v = openSystem();
            v.at = 0;
            Menu.opened = [];
            keyClick(Qt.Key_Return);
            compare(Menu.opened, ["panel:wifi"], "Enter: the menu's action by its id");
            v.at = v.indexOf(1, 0);
            keyClick(Qt.Key_Return);
            compare(Ui.menuPage, "bar", "Enter on Bar: its page");
            tryVerify(() => barLoader.item !== null && barLoader.item.activeFocus, 2000);
            keyClick(Qt.Key_Up);
            compare(Ui.barEdge, "top", "Up: the bar to the top");
            keyClick(Qt.Key_Left);
            compare(Ui.barEdge, "left", "Left: to the left");
            keyClick(Qt.Key_Down);
            compare(Ui.barEdge, "bottom", "Down: back to the bottom");
            keyClick(Qt.Key_R);
            compare(Ui.resets, 1, "R: icons back in order");
            keyClick(Qt.Key_Backspace);
            compare(Ui.menuPage, "settings", "Backspace: back to System");
            v = openSystem();
            v.at = v.flat.length - 1;
            keyClick(Qt.Key_Return);
            compare(Ui.menuPage, "syslist:fix", "Enter on Fix a problem: its list");
            tryVerify(() => listLoader.item !== null && listLoader.item.activeFocus, 2000);
            compare(listLoader.item.rows.length, 5, "five ways to fix a part");
            Menu.opened = [];
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Return);
            compare(Menu.opened, ["sys:bluetooth-restart"], "Down, Enter: the second one runs");
            keyClick(Qt.Key_Backspace);
            compare(Ui.menuPage, "settings", "Backspace: back to System");
        }

        function test_3_typing_searches_backspace_back_esc_closes() {
            const v = openSystem();
            host.searched = [];
            keyClick(Qt.Key_W);
            compare(host.searched, ["w"], "a letter goes to the menu's search");
            const was = host.backs;
            keyClick(Qt.Key_Backspace);
            keyClick(Qt.Key_Backspace);
            verify(host.backs > was, "Backspace with no words goes back");
            openSystem();
            keyClick(Qt.Key_Escape);
            verify(!Ui.launcherOpen, "Esc closes the menu");
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_system_keys.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "system_keys_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "system keys: passed"
