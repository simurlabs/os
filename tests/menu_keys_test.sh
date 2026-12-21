#!/usr/bin/env bash
# shellcheck disable=SC2016  # the QML below is written with literal $
# Every part of the Simurvan menu by keyboard (ADR 0255), driven by real
# key presses: Qt's own qmltestrunner on the offscreen platform (no
# compositor, no screen) loads the menu's own parts and presses keys at
# them (QtTest keyClick), with stand-ins for the shell's services (the
# theme, the Ui state and `simurvan apps`, which the Install page reads):
#
#   - a tab of the menu's strip (MenuTab: Settings, Install, Power...) is
#     reached by Tab and wears the accent ring only while it has the keys;
#   - a page's Back (IconButton with tabStop) is reached by Tab and pressed
#     by Enter and by Space; one without tabStop is skipped as before;
#   - a choice of a few (Segmented) moves the way it is drawn: in a
#     right-to-left page Left goes to the next option;
#   - the Install page: Space installs the app chosen, Tab walks Back and
#     each app's button, Up and Down carry the keys to the next app's
#     button, Enter there installs it, Esc goes back.
#
# The menu's own walk between its places (search, rows, strip) is pure
# logic, MenuText.zoneKey, checked in tests/shell_logic_test.sh.
#
#   tests/menu_keys_test.sh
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
[[ -n $RUNNER ]] || { echo "menu_keys_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/menu-keys.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

# The shell's parts as `qs.components`, as the shell itself imports them.
mkdir -p "$work/imports/qs/services" "$work/imports/qs/components"
cp -r "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

# Stand-ins for the services the parts read.
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
singleton Installs 1.0 Installs.qml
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
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property color success: "#7fbf7a"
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
QtObject { property real textScale: 1 }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property bool keysShown: false; property bool rightToLeft: false }
EOF
cat >"$work/imports/qs/services/Installs.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var sections: [{ id: "languages", title: "Languages", icon: "code" }, { id: "browsers", title: "Browsers", icon: "globe" }]
    property var apps: [
        { id: "python", section: "languages", title: "Python", about: "a language", size: "80 MB", installed: false },
        { id: "go", section: "languages", title: "Go", about: "a language", size: "200 MB", installed: false },
        { id: "rust", section: "languages", title: "Rust", about: "a language", size: "300 MB", installed: false }
    ]
    property var job: null
    property string done: ""
    property string line: ""
    property bool failed: false
    property bool loaded: true
    property var added: []
    property var removed: []
    function inSection(id) { return apps.filter(a => a.section === id); }
    function count(id) { return apps.filter(a => a.section === id && a.installed).length; }
    function refresh() {}
    function add(id) { added = added.concat([id]); }
    function remove(id) { removed = removed.concat([id]); }
}
EOF

cat >"$work/tst_menu_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"

Item {
    id: host
    width: 1000
    height: 700

    // The strip as the menu draws it, after a field that holds the keys.
    property int picked: -1
    Column {
        id: strip
        x: 0
        TextInput { id: search; width: 200; height: 30; activeFocusOnTab: true }
        Repeater {
            id: tabs
            model: ["Apps", "Settings", "Switches", "Install", "Power"]
            MenuTab {
                required property string modelData
                required property int index
                title: modelData
                icon: "settings"
                onPicked: host.picked = index
            }
        }
    }

    // A page's Back, and a quiet button that is no Tab stop.
    property int backs: 0
    property int quiet: 0
    Row {
        id: backs
        x: 300
        TextInput { id: before; width: 100; height: 30; activeFocusOnTab: true }
        IconButton { id: quietButton; name: "x"; label: "Quiet"; onClicked: host.quiet++ }
        IconButton { id: back; name: "chevron-left"; label: "Back to the menu"; tabStop: true; onClicked: host.backs++ }
    }

    // Choices of a few, left to right and right to left.
    property string ltrChoice: "b"
    property string rtlChoice: "b"
    Column {
        x: 300
        y: 60
        width: 300
        Segmented { id: ltr; width: 300; options: [{ id: "a", label: "A" }, { id: "b", label: "B" }, { id: "c", label: "C" }]; current: host.ltrChoice; onChosen: id => host.ltrChoice = id }
        Item {
            width: 300
            height: 40
            LayoutMirroring.enabled: true
            LayoutMirroring.childrenInherit: true
            Segmented { id: rtl; width: 300; options: [{ id: "a", label: "A" }, { id: "b", label: "B" }, { id: "c", label: "C" }]; current: host.rtlChoice; onChosen: id => host.rtlChoice = id }
        }
    }

    property int installBacks: 0
    Loader { id: installLoader; x: 0; y: 200; width: 900; active: false
        sourceComponent: InstallView { focus: true; onBack: host.installBacks++ } }

    // The keyboard's ring of an item: its 2 px accent line, shown.
    function ring(item) {
        for (let i = 0; i < item.children.length; i++) {
            const c = item.children[i];
            if (c.border !== undefined && c.border.width === 2 && Qt.colorEqual(c.border.color, Theme.accent) && c.visible && c.color.a === 0)
                return c;
        }
        return null;
    }

    TestCase {
        name: "MenuKeys"
        when: windowShown

        function test_1_tab_reaches_every_tab_of_the_strip() {
            search.forceActiveFocus();
            for (let i = 0; i < 5; i++)
                verify(host.ring(tabs.itemAt(i)) === null, "no ring before the keys come: " + i);
            for (let i = 0; i < 5; i++) {
                keyClick(Qt.Key_Tab);
                verify(tabs.itemAt(i).activeFocus, "Tab reaches tab " + i);
                verify(host.ring(tabs.itemAt(i)) !== null, "with the accent ring: " + i);
                for (let j = 0; j < 5; j++)
                    if (j !== i)
                        verify(host.ring(tabs.itemAt(j)) === null, "one ring at a time");
            }
            keyClick(Qt.Key_Backtab);
            verify(tabs.itemAt(3).activeFocus, "Shift+Tab back to Install");
        }
        function test_2_a_tab_says_it_can_take_the_keys() {
            compare(tabs.itemAt(1).Accessible.focusable, true);
            compare(tabs.itemAt(1).activeFocusOnTab, true);
        }
        function test_3_back_by_tab_enter_and_space() {
            before.forceActiveFocus();
            keyClick(Qt.Key_Tab);
            verify(back.activeFocus, "Tab skips the quiet button and reaches Back");
            verify(!quietButton.activeFocus);
            keyClick(Qt.Key_Return);
            compare(host.backs, 1, "Enter presses Back");
            keyClick(Qt.Key_Space);
            compare(host.backs, 2, "Space presses Back");
            compare(host.quiet, 0);
        }
        function test_4_segmented_moves_as_drawn() {
            ltr.forceActiveFocus();
            keyClick(Qt.Key_Left);
            compare(host.ltrChoice, "a", "left to right: Left is the one before");
            keyClick(Qt.Key_Right);
            compare(host.ltrChoice, "b");
            rtl.forceActiveFocus();
            keyClick(Qt.Key_Left);
            compare(host.rtlChoice, "c", "right to left: Left is the next one, as drawn");
            keyClick(Qt.Key_Right);
            compare(host.rtlChoice, "b");
        }
        function test_5_install_page_by_keyboard() {
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const v = installLoader.item;
            v.forceActiveFocus();
            Installs.added = [];
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Space);
            compare(Installs.added.join(), "go", "Space installs the app chosen");
            keyClick(Qt.Key_Return);
            compare(Installs.added.join(), "go,go", "Enter too");
            keyClick(Qt.Key_Tab);
            compare(v.Window.activeFocusItem.Accessible.name, "Back to the menu", "Tab reaches Back");
            keyClick(Qt.Key_Space);
            compare(host.installBacks, 1, "Space on Back goes back");
            keyClick(Qt.Key_Tab);
            compare(v.Window.activeFocusItem.Accessible.name, "Install", "then the first app's button");
            compare(v.sel, 0, "and the app chosen follows it");
            keyClick(Qt.Key_Down);
            compare(v.sel, 1);
            compare(v.Window.activeFocusItem.isRowAction, true, "Down carries the keys to the next app's button");
            keyClick(Qt.Key_Return);
            compare(Installs.added.join(), "go,go,go", "Enter on it installs that app");
            keyClick(Qt.Key_Escape);
            compare(host.installBacks, 2, "Esc goes back");
            installLoader.active = false;
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_menu_keys.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|Totals)|Loc:|Actual|Expected|error|Error' "$work/out"
if ((rc != 0)); then
    echo "menu_keys_test: failed (qmltestrunner exit $rc)"
    exit 1
fi
echo "menu keys: passed"
