#!/usr/bin/env bash
# simurvan:lane arch
# System's grid by the keys (ADR 0340), real key presses in the real
# SystemView, BarView and SysListView:
#  - two columns: Up and Down choose a section and its settings show at
#    once; Right (Left right to left) or Enter goes into them, Left or
#    Backspace back out; round at the ends;
#  - Enter opens a page of the card (Bar, Security, Updates, Fix a
#    problem) or the menu's action by its id;
#  - a letter searches every setting, here and inside the pages, each
#    with its page;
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
singleton Fonts 1.0 Fonts.qml
singleton Pointer 1.0 Pointer.qml
singleton Layouts 1.0 Layouts.qml
singleton Defaults 1.0 Defaults.qml
EOF
cat >"$work/imports/qs/services/Defaults.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    signal kept(string kind)
    property bool loaded: true
    property string listFailed: ""
    property string busy: ""
    property string failed: ""
    property int loads: 0
    property var rows: [
        { kind: "browser", title: "Web browser", icon: "globe", install: "browser", default: { id: "chromium.desktop", name: "Chromium", icon: "chromium" }, missing: "", mixed: false, keys_override: false,
          candidates: [{ id: "chromium.desktop", name: "Chromium", icon: "chromium" }, { id: "firefox.desktop", name: "Firefox", icon: "firefox" }] },
        { kind: "terminal", title: "Terminal", icon: "terminal", install: "terminal", default: { id: "Alacritty.desktop", name: "Alacritty", icon: "Alacritty" }, missing: "", mixed: false, keys_override: false,
          candidates: [{ id: "Alacritty.desktop", name: "Alacritty", icon: "Alacritty" }] },
        { kind: "mail", title: "Mail", icon: "mail", install: "mail", default: null, missing: "", mixed: false, keys_override: false, candidates: [] }
    ]
    function load() { loads++; }
    function rowOf(kind) { return rows.find(r => r.kind === kind) || null; }
    function set(kind, id) {}
}
EOF
cat >"$work/imports/qs/services/Pointer.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property bool loaded: true; property bool touchpad: true; property bool tapToClick: true; function refresh() {} }
EOF
# ADR 0370: System's Look names the workspace's layout.
cat >"$work/imports/qs/services/Layouts.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property string current: "tile"; function title(n) { return "Tile"; } }
EOF
cat >"$work/imports/qs/services/Fonts.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property string sans: "Inter" }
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
QtObject { property real textScale: 1; property bool glass: false; property bool glassHere: true; property var choice: ({ theme: "night", by_hour: false }); property string showing: "night"; function glassy(c) { return c } }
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
    property string menuPage: "settings"
    property string menuFrom: ""
    property string defaultsKind: ""
    property int systemSec: -1
    property int systemPick: -1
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
        { id: "panel:wifi", title: "Wi-Fi", icon: "wifi", words: "wifi wireless network internet" },
        { id: "panel:sound", title: "Sound", icon: "volume", words: "sound audio volume speaker microphone" },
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
mkdir -p "$work/imports/Quickshell/Widgets"
cat >"$work/imports/Quickshell/qmldir" <<'EOF'
module Quickshell
singleton Quickshell 1.0 Quickshell.qml
singleton DesktopEntries 1.0 DesktopEntries.qml
EOF
cat >"$work/imports/Quickshell/DesktopEntries.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function heuristicLookup(name) { return null; } }
EOF
cat >"$work/imports/Quickshell/Widgets/qmldir" <<'EOF'
module Quickshell.Widgets
IconImage 1.0 IconImage.qml
EOF
cat >"$work/imports/Quickshell/Widgets/IconImage.qml" <<'EOF'
import QtQuick
Image { property real implicitSize: 0; width: implicitSize; height: implicitSize }
EOF
cat >"$work/imports/Quickshell/Quickshell.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function env(n) { return ""; } function iconPath(n, f) { return ""; } }
EOF

cat >"$work/tst_system_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"
import "file://$ROOT/shell/launcher/bar"
import "file://$ROOT/shell/launcher/defaults"
import "file://$ROOT/shell/launcher/system"

Item {
    id: host
    width: 980
    height: 640
    property int backs: 0
    Flickable {
        id: scroller
        width: 900
        height: host.height
        contentHeight: sysLoader.height
        clip: true
    Loader {
        id: sysLoader
        width: 900
        active: Ui.menuPage === "settings"
        sourceComponent: SystemView {
            focus: true
            onBack: host.backs++
            Component.onCompleted: forceActiveFocus()
        }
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

    Loader {
        id: defaultsLoader
        width: 900
        active: Ui.menuPage === "defaults"
        sourceComponent: DefaultsView {
            focus: true
            onBack: Ui.menuPage = "settings"
        }
    }

    TestCase {
        name: "SystemKeys"
        when: windowShown
        function chosen(v) {
            return v.shown[v.at];
        }
        function openSystem() {
            Ui.launcherOpen = true;
            Ui.menuPage = "settings";
            tryVerify(() => sysLoader.item !== null && sysLoader.item.activeFocus, 2000);
            const v = sysLoader.item;
            v.sec = 0;
            v.pick = -1;
            v.forceActiveFocus();
            return v;
        }

        function test_1_two_columns_the_settings_follow_the_arrow() {
            const v = openSystem();
            compare(v.sections[v.sec].title, "Connect", "the first section");
            compare(v.shown.map(t => t.id).join(), "panel:wifi,panel:bluetooth,panel:sound,panel:display", "its settings already shown");
            keyClick(Qt.Key_Down);
            compare(v.sections[v.sec].title, "Look", "Down: the next section");
            compare(v.shown[0].id, "page:bar", "its settings, as soon as the arrow lands");
            compare(v.pick, -1, "the keys stay on the sections");
            keyClick(Qt.Key_Up);
            keyClick(Qt.Key_Up);
            compare(v.sections[v.sec].title, "Care", "Up from the first: round to the last");
            keyClick(Qt.Key_Right);
            compare(v.pick, 0, "Right: into the settings");
            compare(chosen(v).id, "page:syslist:updates");
            keyClick(Qt.Key_Up);
            compare(chosen(v).id, "page:syslist:fix", "Up from the first setting: round to the last");
            keyClick(Qt.Key_Left);
            compare(v.pick, -1, "Left: back out to the sections");
            compare(v.sections[v.sec].title, "Care", "on the same section");
            keyClick(Qt.Key_Return);
            compare(v.pick, 0, "Enter on a section: into its settings");
            keyClick(Qt.Key_Backspace);
            compare(v.pick, -1, "Backspace: out to the sections");
        }

        function test_2_enter_opens_a_page_or_an_action() {
            let v = openSystem();
            Menu.opened = [];
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Return);
            compare(Menu.opened, ["panel:wifi"], "Enter on Wi-Fi: the menu's action by its id");
            v = openSystem();
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Right);
            compare(Ui.menuPage, "bar", "Right on Bar, which opens a page: its page");
            compare(Ui.menuFrom, "settings", "System is where it came from");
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
            v.sec = 5;
            v.pick = 2;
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

        function test_3_typing_finds_every_setting_with_its_page() {
            const v = openSystem();
            keyClick(Qt.Key_R);
            keyClick(Qt.Key_E);
            keyClick(Qt.Key_S);
            keyClick(Qt.Key_T);
            compare(v.words, "rest", "a letter goes to the search");
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Up);
            compare(v.foundAt, 0, "Up and Down choose among what was found, in the search");
            compare(v.found.map(f => f.path + " > " + f.title).join("; "), "Care > Fix a problem; Fix a problem > Restart Wi-Fi; Fix a problem > Restart Bluetooth; Fix a problem > Restart sound; Fix a problem > Restart desktop shell", "the settings (by name or word) and the actions inside the pages, each with its page");
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            Menu.opened = [];
            keyClick(Qt.Key_Return);
            compare(Menu.opened, ["sys:bluetooth-restart"], "Down, Enter: the one found runs");
            const was = host.backs;
            Ui.launcherOpen = true;
            for (let i = 0; i < 4; i++)
                keyClick(Qt.Key_Backspace);
            compare(v.words, "", "Backspace erases the words");
            compare(host.backs, was, "and stays while there were words");
            keyClick(Qt.Key_Backspace);
            compare(host.backs, was + 1, "Backspace with no words, on the sections: back");
            openSystem();
            keyClick(Qt.Key_Escape);
            verify(!Ui.launcherOpen, "Esc closes the menu");
        }

        function test_4_right_to_left_mirrors_into_and_out() {
            const v = openSystem();
            Ui.rightToLeft = true;
            keyClick(Qt.Key_Left);
            compare(v.pick, 0, "right to left: Left goes into the settings");
            keyClick(Qt.Key_Right);
            compare(v.pick, -1, "and Right comes out");
            // Bar's edges are the screen's: its arrows stay physical.
            Ui.menuPage = "bar";
            tryVerify(() => barLoader.item !== null && barLoader.item.activeFocus, 2000);
            keyClick(Qt.Key_Left);
            compare(Ui.barEdge, "left", "right to left, Bar: Left still moves the bar left");
            keyClick(Qt.Key_Right);
            compare(Ui.barEdge, "right", "and Right right");
            keyClick(Qt.Key_Down);
            Ui.rightToLeft = false;
        }

        function test_4b_space_on_a_section_goes_in() {
            const v = openSystem();
            keyClick(Qt.Key_Space);
            compare(v.pick, 0, "Space on a section: into its settings, never an error");
            keyClick(Qt.Key_Left);
            // From the empty search, too: Space acts, it types nothing.
            v.focusField();
            keyClick(Qt.Key_Space);
            compare(v.pick, 0, "from the empty search, Space on a section goes in");
            compare(v.words, "");
            Menu.opened = [];
            keyClick(Qt.Key_Space);
            compare(Menu.opened, ["panel:wifi"], "and Space on a setting opens it");
            verify(v.Window.activeFocusItem !== null);
            v.pick = -1;
        }

        function test_4c_the_search_knows_every_way_of_writing() {
            const v = openSystem();
            v.focusField();
            for (const c of "wifi")
                keyClick(c);
            compare(v.found.length > 0 ? v.found[0].id : "", "panel:wifi", "wifi finds Wi-Fi");
            for (let i = 0; i < 4; i++)
                keyClick(Qt.Key_Backspace);
            for (const c of "volume")
                keyClick(c);
            compare(v.found.map(f => f.id).join(), "panel:sound", "volume finds Sound by its words");
            for (let i = 0; i < 6; i++)
                keyClick(Qt.Key_Backspace);
            for (const c of "WI FI")
                keyClick(c);
            compare(v.found.length > 0 ? v.found[0].id : "", "panel:wifi", "any case, the words split");
            for (let i = 0; i < 5; i++)
                keyClick(Qt.Key_Backspace);
            compare(v.words, "");
        }

        function test_4d_a_long_word_never_hides_the_name() {
            const v = openSystem();
            Status.wifiSsid = "A very long network name that goes on and on and on and on";
            wait(50);
            function notes(item, out) {
                if (item.objectName === "rowNote" && item.text !== "")
                    out.push(item);
                for (let i = 0; i < item.children.length; i++)
                    notes(item.children[i], out);
                return out;
            }
            const note = notes(v, [])[0];
            verify(note !== null && note.text === Status.wifiSsid, "Wi-Fi's word is the network");
            verify(note.width <= note.parent.parent.width * 0.4 + 1, "at most two fifths of the row: " + note.width + " of " + note.parent.parent.width);
            verify(note.truncated, "shortened");
            Status.wifiSsid = "Home";
        }

        function test_5_the_theme_word_is_the_one_on_screen() {
            const v = openSystem();
            Appearance.choice = { theme: "sunset", by_hour: true };
            Appearance.showing = "porcelain";
            compare(v.sections[1].tiles[2].note, "Porcelain", "by the hour: the theme showing now");
            Appearance.choice = { theme: "night", by_hour: false };
            compare(v.sections[1].tiles[2].note, "Night", "else the one chosen");
        }

        function test_5b_default_apps_is_its_own_section() {
            const v = openSystem();
            compare(v.sections.map(s => s.title).join(), "Connect,Look,Input,Default apps,Every day,Care", "six sections, Default apps after Input");
            compare(v.sections[2].tiles.map(t => t.id).join(), "menu:keyboard,page:pointer,panel:keys", "Input: Keyboard, Touchpad, Shortcuts");
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            compare(v.sections[v.sec].title, "Default apps");
            compare(v.shown.map(t => t.title + "=" + t.note).join(), "Web browser=Chromium,Terminal=Alacritty,Mail=", "each kind with the app that opens it now, none when none");
            verify(v.shown.every(t => v.opensPage(t.id)), "each opens the page: a chevron");
            keyClick(Qt.Key_Right);
            keyClick(Qt.Key_Down);
            compare(chosen(v).title, "Terminal");
            keyClick(Qt.Key_Return);
            compare(Ui.menuPage, "defaults", "Enter on a kind: the Default apps page");
            compare(Ui.menuFrom, "settings");
            tryVerify(() => defaultsLoader.item !== null && defaultsLoader.item.drawer === "terminal", 2000, "with that kind's drawer open");
            tryVerify(() => defaultsLoader.item.Window.activeFocusItem && defaultsLoader.item.Window.activeFocusItem.isApp === true, 2000, "the keys in the drawer");
            compare(Ui.defaultsKind, "", "the wish is used once");
            keyClick(Qt.Key_Backspace);
            compare(defaultsLoader.item.drawer, "", "Backspace: the drawer closes");
            keyClick(Qt.Key_Backspace);
            compare(Ui.menuPage, "settings", "Backspace again: System");
            tryVerify(() => sysLoader.item !== null && sysLoader.item.activeFocus, 2000);
            compare(sysLoader.item.sec, 3, "on the same section");
            compare(sysLoader.item.pick, 1, "and the same row");
            sysLoader.item.pick = -1;
        }

        // A row found by its title, as drawn in the right column.
        function rowTitled(item, title) {
            for (let i = 0; i < item.children.length; i++) {
                const c = item.children[i];
                if (c.title === title && c.chevron !== undefined && c.visible)
                    return c;
                const r = rowTitled(c, title);
                if (r)
                    return r;
            }
            return null;
        }

        function test_5b2_a_clicked_row_is_the_one_back_returns_to() {
            const v = openSystem();
            v.chooseSection(3);
            compare(v.pick, -1, "the section chosen, no row yet");
            const row = rowTitled(v, "Terminal");
            verify(row !== null, "Terminal is drawn in Default apps");
            waitForRendering(v);
            mouseClick(row);
            compare(Ui.menuPage, "defaults", "a click on a kind: the Default apps page");
            tryVerify(() => defaultsLoader.item !== null && defaultsLoader.item.drawer === "terminal", 2000, "with that kind's drawer open");
            tryVerify(() => defaultsLoader.item.Window.activeFocusItem && defaultsLoader.item.Window.activeFocusItem.isApp === true, 2000, "the keys in the drawer");
            keyClick(Qt.Key_Backspace);
            compare(defaultsLoader.item.drawer, "", "Backspace: the drawer closes");
            keyClick(Qt.Key_Backspace);
            compare(Ui.menuPage, "settings", "Backspace again: System");
            tryVerify(() => sysLoader.item !== null && sysLoader.item.activeFocus, 2000);
            compare(sysLoader.item.sec, 3, "on the section clicked in");
            compare(sysLoader.item.pick, 1, "and on the row clicked (review on #403)");
            sysLoader.item.pick = -1;
        }

        function test_5c_typing_finds_the_kinds_with_their_path() {
            const v = openSystem();
            v.focusField();
            for (const c of "browser")
                keyClick(c);
            compare(v.found.map(f => f.path + " > " + f.title).join("; "), "Default apps > Web browser", "browser finds the kind, with its path");
            for (let i = 0; i < 7; i++)
                keyClick(Qt.Key_Backspace);
            for (const c of "default")
                keyClick(c);
            compare(v.found.map(f => f.title).join(), "Web browser,Terminal,Mail", "default finds every kind");
            for (let i = 0; i < 7; i++)
                keyClick(Qt.Key_Backspace);
            for (const c of "terminal")
                keyClick(c);
            compare(v.found.length > 0 ? v.found[0].path + " > " + v.found[0].title : "", "Default apps > Terminal");
            for (let i = 0; i < 8; i++)
                keyClick(Qt.Key_Backspace);
            compare(v.words, "");
        }

        function test_6_the_row_the_keys_are_on_stays_in_sight() {
            const v = openSystem();
            scroller.height = 160;
            scroller.contentY = 0;
            for (let i = 0; i < 5; i++)
                keyClick(Qt.Key_Down);
            compare(v.sections[v.sec].title, "Care");
            tryVerify(() => scroller.contentY > 0, 2000, "a short card scrolls to the section chosen");
            keyClick(Qt.Key_Down);
            tryCompare(scroller, "contentY", 0, 2000, "and back to the top with the first");
            scroller.height = host.height;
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
