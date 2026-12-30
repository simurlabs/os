#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the QML below is written with literal $
# Every part of the Simurvan menu by keyboard (ADR 0255), driven by real
# key presses: Qt's own qmltestrunner on the offscreen platform (no
# compositor, no screen) loads the menu's own parts and presses keys at
# them (QtTest keyClick), with stand-ins for the shell's services (the
# theme, the Ui state and `simurvan apps`, which the Install page reads)
# and for the two shell-runtime modules an app tile imports:
#
#   - a tab of the menu's strip (MenuTab: Settings, Install, Power...) is
#     reached by Tab and wears the accent ring only while it has the keys;
#   - a page's Back (IconButton with tabStop) is reached by Tab and pressed
#     by Enter and by Space; one without tabStop is skipped as before;
#   - a choice of a few (Segmented) moves the way it is drawn: in a
#     right-to-left page Left goes to the next option;
#   - the Install page: Space installs the app chosen, Tab walks Back, the
#     search field and each app's button, Up and Down carry the keys to the
#     next app's button in the same press, as soon as the page opens, Enter
#     there installs it, Backspace with no words goes back (ADR 0342);
#   - the Install page's search (ADR 0258): typing anywhere on it lands in
#     its field; the list's apps first, then Packages without
#     the list's own again; Down from the field reaches the first row's
#     button, Down again a package's; Enter asks about it in the sheet,
#     Enter there confirms, Esc calls it off, offline Enter changes
#     nothing; Esc closes the whole menu, Backspace erases the words,
#     then goes back (ADR 0342); Left and Right walk
#     the sections to Installed by you;
#   - Default apps (ADR 0259): Up and Down (J, K) walk the kinds, Enter
#     or Space opens a kind's apps with the keys on the one in use, Enter
#     on another chooses it and the keys come back to the kind, a kind with
#     no app offers Install searched for it, Backspace closes the drawer,
#     then goes back, Esc closes the whole menu (ADR 0342);
#   - a small menu of the menu's own parts (AppTile, the Sound LiveTile,
#     MenuTab) driven by its own key decision (MenuText.keyOwner): Tab
#     carries one ring from the rows to the strip, a tile chosen while the
#     strip has the keys wears none; Space on the Sound tile mutes and
#     types nothing; typing on the strip with a page open closes the page
#     and the words land in the search.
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
singleton Defaults 1.0 Defaults.qml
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
    property color glassHover: Qt.alpha(text, 0.07)
    property color glassPressed: Qt.alpha(text, 0.13)
    property color cursorFill: glassHover
    property color cursorEdge: Qt.alpha(text, 0.20)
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
QtObject { signal realMove; property bool keysShown: false; function key(event, letters) { const k = event.key; if ([Qt.Key_Left, Qt.Key_Right, Qt.Key_Up, Qt.Key_Down, Qt.Key_Tab, Qt.Key_Backtab, Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown].indexOf(k) >= 0 || letters === true && [Qt.Key_H, Qt.Key_J, Qt.Key_K, Qt.Key_L].indexOf(k) >= 0) keysShown = true; } function pointerMoved(p) {} property bool rightToLeft: false; property string installWords: ""; property bool launcherOpen: true; property string defaultsKind: "" }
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
    property bool cancellable: false
    // The repositories, as `simurvan apps search` answers.
    property var pool: [
        { name: "go", repo: "extra", version: "2:1.23-1", about: "the Go language", size: "200 MB", installed: false, app: false, curated: "go" },
        { name: "gogs", repo: "extra", version: "0.13-1", about: "a Git service", size: "40 MB", installed: false, app: false },
        { name: "gopass", repo: "extra", version: "1.15-1", about: "a password store", size: "20 MB", installed: true, app: false }
    ]
    property string query: ""
    property var found: []
    property int total: 0
    property string findState: ""
    property bool online: true
    property var mine: [{ name: "gopass", title: "gopass", version: "1.15-1", about: "a password store", size: "20 MB", app: false }]
    property bool mineLoaded: true
    property var info: null
    property string asking: ""
    property string askVerb: ""
    // Packages (ADR 0362), as the list file has them.
    property bool packagesWanted: false
    property var packages: [{ name: "gogs", repo: "extra", installed: false }, { name: "gopass", repo: "extra", installed: true }, { name: "zsh", repo: "extra", installed: false }]
    property int packagesCount: 3
    property bool packagesLoaded: true
    property bool multilibOff: false
    function multilibOn() {}
    property var asked: []
    property var confirmed: []
    function inSection(id) { return apps.filter(a => a.section === id); }
    function count(id) { return apps.filter(a => a.section === id && a.installed).length; }
    function match(q) { return apps.filter(a => a.title.toLowerCase().indexOf(q.toLowerCase()) >= 0); }
    function search(q) {
        query = q;
        found = q.trim() === "" ? [] : pool.filter(p => p.name.indexOf(q.trim()) >= 0);
        total = found.length;
        findState = q.trim() === "" ? "" : "ok";
    }
    function refresh() {}
    function loadMine() {}
    function add(id) { added = added.concat([id]); }
    function remove(id) { removed = removed.concat([id]); }
    function ask(name, verb) {
        asked = asked.concat([verb + " " + name]);
        asking = name;
        askVerb = verb;
        info = { name: name, repo: "extra", version: "1", about: "x", installed: verb === "remove", app: false, online: online, busy: "", brings: ["a"], download: "1 MB", disk: "2 MB", removable: verb === "remove", why: "", takes: [], frees: "1 MB" };
    }
    function dismiss() { asking = ""; askVerb = ""; info = null; }
    function confirm() { confirmed = confirmed.concat([askVerb + " " + asking]); dismiss(); }
    function cancel() {}
}
EOF

# Default apps (ADR 0259), as `simurvan defaults list --json` answers.
cat >"$work/imports/qs/services/Defaults.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject {
    property var rows: [
        { kind: "browser", title: "Web browser", icon: "globe", install: "browser", default: { id: "b.desktop", name: "Bee", icon: "" }, from: "user", missing: "", mixed: false, keys_override: false,
          candidates: [{ id: "a.desktop", name: "Aye", icon: "" }, { id: "b.desktop", name: "Bee", icon: "" }, { id: "c.desktop", name: "Sea", icon: "" }] },
        { kind: "mail", title: "Mail", icon: "mail", install: "mail", default: null, from: "none", missing: "", mixed: false, keys_override: false, candidates: [] }
    ]
    property bool loaded: true
    property string listFailed: ""
    property int loads: 0
    property string busy: ""
    property string failed: ""
    property var chosen: []
    signal kept(string kind)
    function load() { loads++; }
    function set(kind, id) { chosen = chosen.concat([kind + " " + id]); }
}
EOF

# Small stand-ins for the two shell-runtime modules a tile imports: the
# icon path of an app (none here) and its icon picture (an Image).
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
cat >"$work/imports/Quickshell/Quickshell.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { function iconPath(name, fallback) { return ""; } }
EOF
cat >"$work/imports/Quickshell/Widgets/qmldir" <<'EOF'
module Quickshell.Widgets
IconImage 1.0 IconImage.qml
EOF
cat >"$work/imports/Quickshell/Widgets/IconImage.qml" <<'EOF'
import QtQuick
Image { property real implicitSize: 0; width: implicitSize; height: implicitSize }
EOF

cat >"$work/tst_menu_keys.qml" <<EOF
import QtQuick
import QtTest
import qs.components
import qs.services
import "file://$ROOT/shell/launcher"
import "file://$ROOT/shell/launcher/defaults"
import "file://$ROOT/shell/launcher/install"
import "file://$ROOT/shell/services/MenuText.js" as MenuText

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

    // A small menu from the menu's own parts: the search field, a home row
    // (AppTile, the Sound LiveTile), the strip (MenuTab), a page that can
    // be open inside the card, and the menu's own decision of who answers
    // a key (MenuText.keyOwner). Each tile's and tab's ring is bound as
    // the menu binds it. (The menu's window itself needs the shell's
    // runtime; tests/shell_logic_test.sh checks it asks keyOwner too.)
    Item {
        id: menu
        x: 0
        y: 120
        width: 600
        height: 70
        property string zone: "search"
        property int at: 0
        property int railAt: 0
        property bool page: false
        property bool muted: false
        readonly property var tiles: ["files", "sound"]
        function goZone(z) {
            zone = z;
            if (z === "rail")
                menuTabs.itemAt(railAt).forceActiveFocus();
            else if (z === "body")
                menuRows.forceActiveFocus();
            else if (page)
                pageItem.forceActiveFocus();
            else
                menuSearch.forceActiveFocus();
        }
        function key(event, zone) {
            const name = event.key === Qt.Key_Tab ? "tab" : event.key === Qt.Key_Backtab ? "backtab" : event.key === Qt.Key_Space ? "space" : event.key === Qt.Key_Left ? "left" : event.key === Qt.Key_Right ? "right" : event.key === Qt.Key_Escape ? "escape" : "";
            const types = event.text !== "" && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127;
            const who = MenuText.keyOwner({ name: name, page: page, types: types, erases: event.key === Qt.Key_Backspace, slider: zone === "body" && tiles[at] === "sound" && (name === "left" || name === "right" || name === "space"), ctrl: false, alt: false, zone: zone, rail: railAt, tabs: 2, atStart: at === 0 });
            if (who.owner === "slider" && name === "space")
                muted = !muted;
            else if (who.owner === "zone" && who.act.zone !== undefined)
                goZone(who.act.zone);
            else if (who.owner === "zone" && who.act.rail !== undefined)
                railAt = who.act.rail;
            else if (who.owner === "type" && zone !== "search") {
                if (who.closePage)
                    page = false;
                goZone("search");
                menuSearch.insert(menuSearch.cursorPosition, event.text);
            } else if (zone === "body" && name === "right")
                at = Math.min(tiles.length - 1, at + 1);
            else
                return;
            event.accepted = true;
        }
        TextInput {
            id: menuSearch
            width: 100
            height: 30
            Keys.onPressed: event => { if (event.key === Qt.Key_Tab) menu.key(event, "search"); }
        }
        FocusScope {
            id: menuRows
            x: 110
            width: 300
            height: 70
            Keys.onPressed: event => menu.key(event, "body")
            Row {
                AppTile { id: filesTile; title: "Files"; glyph: "folder"; selected: menu.at === 0 && menu.zone !== "rail"; ring: selected && menu.zone === "body" }
                LiveTile { id: soundTile; title: "Sound"; selected: menu.at === 1 && menu.zone !== "rail"; ring: selected && menu.zone === "body" }
            }
        }
        Column {
            x: 420
            Repeater {
                id: menuTabs
                model: ["Apps", "Settings"]
                MenuTab {
                    required property string modelData
                    required property int index
                    title: modelData
                    icon: "settings"
                    ring: menu.zone === "rail" && menu.railAt === index
                    Keys.onPressed: event => menu.key(event, "rail")
                }
            }
        }
        Item { id: pageItem; focus: false; Keys.onPressed: event => { if (event.key === Qt.Key_Tab) { menu.goZone("rail"); event.accepted = true; } } }
        // Every ring in the small menu that is on.
        function rings() {
            const on = [];
            // ADR 0346: where the keys are, read from the tile; no ring is
            // drawn, the keys' light is the pointer's glass (ADR 0372: with
            // its 1 px glass edge, or a live tile's hairline, never more).
            if (filesTile.ring && filesTile.children[0].border.width <= 1) on.push("Files");
            if (soundTile.ring && soundTile.border.width <= 1) on.push("Sound");
            for (let i = 0; i < 2; i++)
                if (host.ring(menuTabs.itemAt(i)) !== null) on.push(menuTabs.itemAt(i).title);
            return on.join();
        }
    }
    property int installBacks: 0
    Loader { id: installLoader; x: 0; y: 200; width: 900; active: false
        sourceComponent: InstallView { focus: true; onBack: host.installBacks++ } }

    property int defaultsBacks: 0
    property var installWords: []
    Loader { id: defaultsLoader; x: 0; y: 200; width: 700; active: false
        sourceComponent: DefaultsView { focus: true; onBack: host.defaultsBacks++; onInstall: words => host.installWords = host.installWords.concat([words]) } }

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
        function test_6_one_ring_at_a_time_on_the_tiles() {
            menu.at = 0;
            menu.page = false;
            menuSearch.text = "";
            menu.goZone("search");
            verify(filesTile.selected, "the first tile is chosen under the search");
            compare(menu.rings(), "", "with the keys in the search no tile rings (the pill does)");
            Ui.keysShown = true;
            verify(Qt.colorEqual(filesTile.children[0].color, Theme.cursorFill), "the chosen tile wears the pointer's glass while the keys have the light (ADR 0346, 0372)");
            keyClick(Qt.Key_Tab);
            compare(menu.zone, "body");
            compare(menu.rings(), "Files", "on the rows the chosen AppTile wears the ring, alone");
            keyClick(Qt.Key_Right);
            compare(menu.rings(), "Sound", "and the chosen LiveTile");
            keyClick(Qt.Key_Tab);
            compare(menu.zone, "rail");
            compare(menu.rings(), "Apps", "on the strip only the tab rings");
            keyClick(Qt.Key_Tab);
            compare(menu.zone, "search");
            verify(soundTile.selected);
            compare(menu.rings(), "", "back in the search no tile rings");
            verify(Qt.colorEqual(soundTile.color, Theme.cursorFill), "the chosen LiveTile shows the glass instead");
            Ui.keysShown = false;
            verify(Qt.colorEqual(soundTile.color, "transparent"), "with the pointer's light and no pointer on it, nothing lights it (ADR 0372: one light)");
        }
        function test_7_space_on_the_sound_tile_mutes() {
            menu.at = 1;
            menu.muted = false;
            menuSearch.text = "";
            menu.goZone("body");
            keyClick(Qt.Key_Space);
            compare(menu.muted, true, "Space mutes");
            compare(menuSearch.text, "", "and types no blank in the search");
            compare(menu.zone, "body", "the keys stay on the tile");
            keyClick(Qt.Key_Space);
            compare(menu.muted, false, "Space again unmutes");
        }
        function test_8_typing_on_the_strip_with_a_page_open() {
            menu.page = true;
            menuSearch.text = "";
            menu.railAt = 1;
            menu.goZone("rail");
            keyClick(Qt.Key_F);
            keyClick(Qt.Key_I);
            compare(menu.page, false, "the page closes");
            compare(menu.zone, "search");
            verify(menuSearch.activeFocus, "the keys are in the search field");
            compare(menuSearch.text, "fi", "and the words are searched");
            menu.page = true;
            menu.goZone("rail");
            keyClick(Qt.Key_Tab);
            compare(menu.page, true, "Tab on the strip goes back into the open page");
            verify(pageItem.activeFocus);
            menu.page = false;
        }
        // Default apps (ADR 0259): the rows by Up and Down, a kind's apps
        // by Enter with the keys on the one in use, Enter on another
        // chooses it and the keys come back to the kind; a kind with no app
        // offers Install searched for it; Esc closes the drawer, then goes
        // back.
        function test_9_default_apps_by_keyboard() {
            defaultsLoader.active = true;
            tryVerify(() => defaultsLoader.item !== null);
            const v = defaultsLoader.item;
            v.forceActiveFocus();
            tryVerify(() => v.Window.activeFocusItem && v.Window.activeFocusItem.isKind === true, 3000, "the keys start on the first kind");
            const f = () => v.Window.activeFocusItem;
            compare(f().kind, "browser");
            keyClick(Qt.Key_Down);
            compare(f().kind, "mail", "Down: the next kind");
            keyClick(Qt.Key_K);
            compare(f().kind, "browser", "K: the kind before");
            keyClick(Qt.Key_Return);
            compare(v.drawer, "browser", "Enter opens its apps");
            tryVerify(() => f().isApp === true && f().title === "Bee", 3000, "on the one in use");
            verify(f().current, "checked");
            keyClick(Qt.Key_Down);
            compare(f().title, "Sea", "Down: the next app");
            keyClick(Qt.Key_Return);
            compare(Defaults.chosen, ["browser c.desktop"], "Enter chooses it for the kind");
            compare(v.drawer, "", "the drawer closes");
            tryVerify(() => f().isKind === true && f().kind === "browser", 3000, "the keys are back on the kind");
            keyClick(Qt.Key_Space);
            compare(v.drawer, "browser", "Space opens it too");
            // ADR 0342: Backspace goes back one level, Esc closes the menu.
            keyClick(Qt.Key_Backspace);
            compare(v.drawer, "", "Backspace closes the drawer");
            tryVerify(() => f().isKind === true && f().kind === "browser", 3000);
            compare(host.defaultsBacks, 0, "and does not go back yet");
            Ui.launcherOpen = true;
            keyClick(Qt.Key_Escape);
            verify(!Ui.launcherOpen, "Esc closes the whole menu");
            compare(host.defaultsBacks, 0, "without a step back first");
            Ui.launcherOpen = true;
            keyClick(Qt.Key_J);
            keyClick(Qt.Key_Return);
            compare(v.drawer, "mail");
            tryVerify(() => f().isInstall === true, 3000, "a kind with no app: the keys on Install");
            keyClick(Qt.Key_Return);
            compare(host.installWords, ["mail"], "Install, searched for the kind");
            keyClick(Qt.Key_Backspace);
            keyClick(Qt.Key_Backspace);
            compare(host.defaultsBacks, 1, "Backspace again goes back");
            defaultsLoader.active = false;
        }
        // A kind split between apps: Enter on the app checked sets every
        // type of the kind to it, as the row promises.
        function test_9b_default_apps_a_split_kind_is_made_whole() {
            const rows = Defaults.rows;
            Defaults.rows = rows.map(r => r.kind === "browser" ? Object.assign({}, r, { mixed: true }) : r);
            Defaults.chosen = [];
            defaultsLoader.active = true;
            tryVerify(() => defaultsLoader.item !== null);
            const v = defaultsLoader.item;
            v.forceActiveFocus();
            const f = () => v.Window.activeFocusItem;
            tryVerify(() => f() && f().isKind === true && f().kind === "browser", 3000);
            keyClick(Qt.Key_Return);
            tryVerify(() => f().isApp === true && f().title === "Bee", 3000, "on the one in use");
            keyClick(Qt.Key_Return);
            compare(Defaults.chosen, ["browser b.desktop"], "Enter on the checked app sets the whole kind");
            Defaults.rows = rows;
            defaultsLoader.active = false;
        }
        // The list could not be read: said, never "Reading" forever, and
        // Try again reads it again, by keyboard.
        // ADR 0367: a page closed in the same frame as work it put off to
        // after the frame (the keys put back after a choice, the sheet's
        // way back to its row) says nothing: that work dies with it.
        // Qt.callLater ran it on a page already gone ("TypeError: Property
        // 'indexOf' of object DefaultsView ... is not a function" in CI on
        // Qt 6.10, where a page's functions go the moment it is unloaded).
        function test_9z_a_closed_page_says_nothing() {
            failOnWarning(/TypeError|ReferenceError/);
            defaultsLoader.active = true;
            tryVerify(() => defaultsLoader.item !== null);
            defaultsLoader.item.choose("browser", "b.desktop");
            defaultsLoader.active = false;
            wait(50);
            Defaults.chosen = [];
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const v = installLoader.item;
            Installs.online = true;
            Installs.ask("big", "add");
            Installs.info = { name: "big", repo: "extra", version: "1", about: "x", installed: false, app: false, online: true, busy: "", brings: ["a"], download: "1 MB", disk: "2 MB", removable: false, why: "", takes: [], frees: "" };
            tryVerify(() => v.sheetShown);
            installLoader.active = false;
            Installs.dismiss();
            wait(50);
        }

        function test_9c_default_apps_a_list_that_failed_says_so() {
            const rows = Defaults.rows;
            Defaults.rows = [];
            Defaults.loaded = false;
            Defaults.listFailed = "simurvan: not found";
            defaultsLoader.active = true;
            tryVerify(() => defaultsLoader.item !== null);
            const v = defaultsLoader.item;
            const before = Defaults.loads;
            v.forceActiveFocus();
            const f = () => v.Window.activeFocusItem;
            tryVerify(() => f() && f().isRetry === true, 3000, "the keys on Try again");
            verify(v.reading === false, "not shown as still reading");
            keyClick(Qt.Key_Return);
            compare(Defaults.loads, before + 1, "Enter reads the list again");
            Defaults.listFailed = "";
            Defaults.loaded = true;
            Defaults.rows = rows;
            defaultsLoader.active = false;
        }
        // Opened from Default apps: the page searches the words it was
        // given at once, and takes them only once.
        function test_9d_install_opened_for_a_kind_searches_it() {
            Ui.installWords = "go";
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            compare(Installs.query, "go", "searched for the kind as it opens");
            compare(Ui.installWords, "", "the words are taken once");
            installLoader.active = false;
            Installs.search("");
        }
        function test_5_install_page_by_keyboard() {
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const v = installLoader.item;
            v.forceActiveFocus();
            Installs.added = [];
            // Keys pressed the moment the page opens, before the list has
            // drawn a frame (its rows past the first are made at its next
            // layout): Down from the first app's button carries the keys
            // to the next app's button at once, and Enter installs that app.
            keyClick(Qt.Key_Tab);
            compare(v.Window.activeFocusItem.Accessible.name, "Back to the menu", "Tab reaches Back " + v.Window.activeFocusItem);
            keyClick(Qt.Key_Tab);
            compare(v.Window.activeFocusItem.Accessible.name, "Search 3 packages", "then the search field, named by the package count");
            keyClick(Qt.Key_Tab);
            compare(v.Window.activeFocusItem.Accessible.name, "Install", "then the first app's button");
            compare(v.Window.activeFocusItem.index, 0, "the first app's own button");
            compare(v.sel, 0, "and the app chosen follows it");
            keyClick(Qt.Key_Down);
            compare(v.sel, 1);
            compare(v.Window.activeFocusItem.isRowAction, true, "Down carries the keys to an app's button");
            compare(v.Window.activeFocusItem.index, 1, "the next app's own button");
            keyClick(Qt.Key_Return);
            compare(Installs.added.join(), "go", "Enter on it installs that app");
            keyClick(Qt.Key_Up);
            compare(v.Window.activeFocusItem.index, 0, "Up carries them back");
            keyClick(Qt.Key_Backspace);
            compare(host.installBacks, 1, "Backspace from a button, no words, goes back (ADR 0342)");
            // From the page itself, opened again: Space and Enter install
            // the app chosen, Space on Back goes back.
            installLoader.active = false;
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const p = installLoader.item;
            p.forceActiveFocus();
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Space);
            compare(Installs.added.join(), "go,go", "Space installs the app chosen");
            keyClick(Qt.Key_Return);
            compare(Installs.added.join(), "go,go,go", "Enter too");
            keyClick(Qt.Key_Tab);
            compare(p.Window.activeFocusItem.Accessible.name, "Back to the menu", "Tab from the page reaches Back");
            keyClick(Qt.Key_Space);
            compare(host.installBacks, 2, "Space on Back goes back");
            installLoader.active = false;
        }
        function test_6_install_search_by_keyboard() {
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const v = installLoader.item;
            v.forceActiveFocus();
            Installs.asked = [];
            Installs.confirmed = [];
            Installs.online = true;
            const backs = host.installBacks;
            // Typing on the page lands in its field.
            keyClick(Qt.Key_G);
            keyClick(Qt.Key_O);
            compare(v.words, "go", "typed into the field");
            compare(v.Window.activeFocusItem.Accessible.name, "Search 3 packages", "the field has the keys");
            // The list's Go first, then Packages, without Go again.
            compare(v.rows.map(r => r.kind).join(), "app,head,plain,plain");
            compare(v.rows[2].pkg.name, "gogs");
            compare(v.rows[3].pkg.name, "gopass");
            // Down from the field: the first row's button; Down: a package's.
            keyClick(Qt.Key_Down);
            compare(v.Window.activeFocusItem.isRowAction, true, "Down reaches the first row's button");
            compare(v.Window.activeFocusItem.index, 0);
            keyClick(Qt.Key_Down);
            compare(v.Window.activeFocusItem.index, 2, "the header is passed over");
            compare(v.Window.activeFocusItem.Accessible.name, "Install");
            // Enter asks first; Enter in the sheet confirms.
            keyClick(Qt.Key_Return);
            compare(Installs.asked.join(), "add gogs");
            verify(v.sheetShown, "the sheet says what comes with it");
            keyClick(Qt.Key_Return);
            compare(Installs.confirmed.join(), "add gogs", "Enter in the sheet installs it");
            verify(!v.sheetShown);
            // The keys back on the package's button; Down: an installed
            // one's Installed, its removal asked first; Esc calls it off.
            wait(0);
            compare(v.Window.activeFocusItem.index, 2, "the keys are back on the row");
            keyClick(Qt.Key_Down);
            compare(v.Window.activeFocusItem.Accessible.name, "Installed");
            keyClick(Qt.Key_Space);
            compare(Installs.asked.join(), "add gogs,remove gopass");
            keyClick(Qt.Key_Escape);
            verify(!v.sheetShown, "Esc calls it off");
            compare(Installs.confirmed.join(), "add gogs", "and nothing was changed");
            compare(host.installBacks, backs, "Esc in the sheet does not leave the page");
            // Offline: the sheet says so and Enter changes nothing.
            Installs.online = false;
            wait(0);
            keyClick(Qt.Key_Up);
            keyClick(Qt.Key_Return);
            verify(v.sheetShown);
            keyClick(Qt.Key_Return);
            compare(Installs.confirmed.join(), "add gogs", "offline, nothing is installed");
            keyClick(Qt.Key_Escape);
            Installs.online = true;
            wait(0);
            // ADR 0342: Esc closes the whole menu, words or not; the words
            // erase with Backspace, and the page stays while there are any.
            Ui.launcherOpen = true;
            keyClick(Qt.Key_Escape);
            verify(!Ui.launcherOpen, "Esc closes the menu");
            Ui.launcherOpen = true;
            while (v.words !== "")
                keyClick(Qt.Key_Backspace);
            compare(host.installBacks, backs, "erasing the words stays");
            // With no words, Right walks the sections, Packages, then
            // Installed by you.
            keyClick(Qt.Key_Right);
            compare(v.current, "browsers");
            keyClick(Qt.Key_Right);
            compare(v.current, "packages", "then Packages");
            compare(v.rows.map(r => r.kind).join(), "plain,plain,plain");
            keyClick(Qt.Key_Right);
            compare(v.current, "mine", "then Installed by you");
            compare(v.rows.map(r => r.kind).join(), "mine");
            keyClick(Qt.Key_Backspace);
            compare(host.installBacks, backs + 1, "then Backspace, no words, goes back");
            installLoader.active = false;
        }
        function test_9_the_sheet_shows_every_name_and_why_it_cannot() {
            installLoader.active = true;
            tryVerify(() => installLoader.item !== null);
            const v = installLoader.item;
            Installs.online = true;
            Installs.ask("big", "add");
            const many = [];
            for (let k = 0; k < 60; k++)
                many.push("package-number-" + k);
            Installs.info = { name: "big", repo: "extra", version: "1", about: "x", installed: false, app: false, online: true, busy: "", brings: many, download: "1 MB", disk: "2 MB", removable: false, why: "", takes: [], frees: "" };
            tryVerify(() => v.sheetShown);
            wait(0);
            // A long plan: every name readable, wrapped, in a part that
            // scrolls inside the sheet.
            const list = findChild(v, "sheetNames");
            verify(list !== null && list.visible, "the names have their own part");
            const names = findChild(v, "sheetNamesText");
            verify(!names.truncated, "no name is cut off");
            verify(names.lineCount > 3, "they wrap");
            verify(names.text.indexOf("package-number-59") >= 0, "the last one is there");
            verify(list.contentHeight > list.height && list.interactive, "longer than the room: it scrolls");
            verify(list.height <= 120, "and leaves the buttons their room");
            // The keys read them too: Down and Up scroll the names and
            // stay in the sheet.
            const on = v.Window.activeFocusItem;
            verify(on.Accessible.name === "Install" || on.Accessible.name === "Cancel", "the keys are in the sheet");
            keyClick(Qt.Key_Down);
            keyClick(Qt.Key_Down);
            verify(list.contentY > 0, "Down scrolls the names");
            compare(v.Window.activeFocusItem, on, "and the keys stay on the button");
            verify(v.sheetShown);
            keyClick(Qt.Key_End);
            compare(list.contentY, list.contentHeight - list.height, "End: the last names");
            keyClick(Qt.Key_Up);
            verify(list.contentY < list.contentHeight - list.height, "Up scrolls back");
            keyClick(Qt.Key_Home);
            compare(list.contentY, 0, "Home: the first names");
            // pacman could not plan it: its own words say why.
            Installs.info = { name: "big", failed: true, why: "pacman failed (exit 1): error: target not found: libfoo" };
            wait(0);
            const stop = findChild(v, "sheetStop");
            verify(stop.text.indexOf("target not found: libfoo") >= 0, stop.text);
            Installs.dismiss();
            installLoader.active = false;
        }
    }
}
EOF
# The window's next frame is held back (QT_QPA_UPDATE_IDLE_TIME), so the
# keys land before the parts lay themselves out at that frame, as they do
# on a fast machine whatever its speed here.
QT_QPA_UPDATE_IDLE_TIME=10000 QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_menu_keys.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "menu_keys_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "menu keys: passed"
