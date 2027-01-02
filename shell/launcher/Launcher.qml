import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import Quickshell.Services.Pipewire
import qs.services
import qs.components
import qs.launcher.appearance
import qs.launcher.bar
import qs.launcher.catalog
import qs.launcher.channel
import qs.launcher.clipboard
import qs.launcher.defaults
import qs.launcher.emoji
import qs.launcher.fonts
import qs.launcher.install
import qs.launcher.keyboard
import qs.launcher.pointer
import qs.launcher.layouts
import qs.launcher.symbols
import qs.launcher.system
import "../services/MenuText.js" as MenuText

// The Simurvan menu (ADR 0188; its words, sums and sections ADR 0217; the
// shell's own look ADR 0245): SUPER+Space, or the bar's Simurgh. One
// opaque card in the middle of the screen, square at its corners, no line
// around it, a soft wide shadow and the desktop only lightly dimmed.
//
// On its starting edge a slim strip of tabs: Apps, Settings, Switches,
// Install, Power (Ctrl+Tab and Ctrl+Shift+Tab move between them). Apps is
// the home: the search field at the top (nothing to read before it: ADR 0372),
// the apps you use most as large bare icons (Alt+1 to Alt+6 opens one) and live tiles under them: Wi-Fi, Sound
// with its slider, the theme, the battery where there is one. The arrows
// move over the tiles, Enter opens one, Left and Right move a chosen
// slider. All apps opens the app grid. Each other tab lists its groups.
//
// Typing searches everything at once, from an index built when the list
// changes (never on a key): the results fall into sections, the letters
// that matched are lit, a sum (2+3*4, 15% of 80) is answered on the first
// row, Enter copies it. Esc clears the words, then goes back, then home,
// then closes. Appearance, Keyboard and Install open inside the card, so
// the card never changes size.
//
// Every part of it by keyboard (ADR 0255): Tab walks the search field,
// what is under it and the strip of tabs, Shift+Tab back; the one with
// the keys wears the accent ring. In the strip Up and Down choose a tab,
// Enter or Space opens it; the arrow toward the strip from the first tile
// (or from a row) reaches it, the other arrow comes back. In a
// right-to-left menu Left and Right follow the mirrored rows. Typing
// always goes to the search field. From a page inside the card Tab walks
// its controls and then the strip.
//
// Fast by construction: the window is made once per screen and only shown;
// it opens with render-thread animators (opacity and scale of one item, no
// script per frame and no layout while it moves); views cross-fade instead
// of resizing; tests/menu_perf_test.sh holds it to its budget.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.launcherOpen && onThisScreen

    // Made once per screen and never taken off it (ADR 0245). Closed, the
    // window is clear, takes no pointer and no keys, and sits on the
    // bottom layer, under every window (a full-screen game or video covers
    // it and still goes straight to the screen); opening lifts it over
    // everything and draws the card in the same frame. Its graphics
    // context, glyphs and pictures stay, so nothing is built again on
    // open (hiding the window threw them away: in the headless software
    // preview each open cost ~30 MB that never came back, and the first
    // frame came about three times later).
    visible: true
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    mask: open ? null : closedMask
    Region {
        id: closedMask
    }
    WlrLayershell.namespace: "simurvan-menu"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // The tab shown, one of Menu.tabs.
    property string tab: "apps"
    // Apps: the grid of every app instead of the home.
    property bool allApps: false
    // True while an open resets the menu: its view switch is not faded (ADR 0345).
    property bool opening: false
    // What the list shows: rows, with section headers.
    property var results: []
    property int current: 0
    onCurrentChanged: {
        list.currentIndex = current;
        grid.currentIndex = current;
    }
    // The home's cursor: the apps used most, then the live tiles.
    property int homeAt: 0
    // ADR 0372: the pointer moves the one cursor. A tile or a row the
    // pointer comes onto (after a real move: Ui.keysShown is false) becomes
    // the chosen one, so Enter opens what is lit and the arrows go on from
    // there; the keys' zone follows it into the body.
    function pointHome(i) {
        if (Ui.keysShown || i < 0 || i >= win.rowA + win.tiles.length)
            return;
        win.homeAt = i;
        win.leaveRail();
    }
    function pointAt(i) {
        if (Ui.keysShown || i < 0 || i >= win.results.length || win.results[i].kind === "Header")
            return;
        win.current = i;
        win.leaveRail();
    }
    // The pointer took the cursor off the strip of tabs: the keys follow
    // it, so Enter opens what is lit, not the tab that had the focus.
    function leaveRail() {
        if (win.zone !== "rail")
            return;
        win.zone = "body";
        field.input.forceActiveFocus();
    }
    // Where the keys are (ADR 0255): "search", "body" or "rail", and the
    // tab chosen in the strip while it has them.
    property string zone: "search"
    property int railAt: 0
    readonly property string query: field.text
    readonly property bool searching: query.trim() !== ""
    readonly property bool home: tab === "apps" && !allApps && !searching && Ui.menuPage === ""
    readonly property bool appGrid: tab === "apps" && allApps && !searching
    // The apps used most, for the row at the top: read when the menu
    // opens, never in a binding that runs on every frame.
    property var frequent: []
    // The live tiles at home, by id, in their order.
    readonly property var tiles: Status.battery ? ["wifi", "sound", "theme", "battery"] : ["wifi", "sound", "theme"]
    readonly property string tabTitle: {
        const t = Menu.tabs.find(x => x.id === win.tab);
        return t ? t.title : "";
    }

    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker {
        objects: win.sink ? [win.sink] : []
    }

    // Read from the field itself: this runs from the field's own change,
    // before the bindings above have caught up.
    function refresh() {
        let rows;
        const text = field.text;
        if (text.trim() !== "") {
            rows = MenuText.sectioned(Menu.search(text));
            // ADR 0311: a setting in plain words is done by Enter, first.
            const cmd = MenuText.command(text, LiveSettings.facts());
            if (cmd !== null) {
                const a = Actions.byId(cmd.id);
                rows = [
                    {
                        id: "command",
                        kind: "Command",
                        title: cmd.title,
                        icon: a && a.icon ? a.icon : "sliders",
                        command: cmd
                    }
                ].concat(rows);
            }
            const v = MenuText.calc(text);
            if (v !== null)
                rows = [
                    {
                        id: "calc",
                        kind: "Calc",
                        title: MenuText.calcText(v),
                        icon: "calculator"
                    }
                ].concat(rows);
        } else if (win.tab === "apps") {
            rows = win.allApps ? Menu.inGroup("apps") : [];
        } else {
            rows = Menu.tabRows(win.tab);
        }
        win.results = rows;
        win.current = MenuText.firstRow(rows);
        // A new model puts a view's current item back to the first row;
        // the light goes where the selection is, a section name never.
        list.currentIndex = win.current;
        grid.currentIndex = win.current;
        list.positionViewAtBeginning();
        grid.positionViewAtBeginning();
    }
    function showTab(id, apps) {
        if (Menu.tabs.findIndex(t => t.id === id) < 0)
            return;
        win.tab = id;
        win.allApps = apps === true;
        win.homeAt = 0;
        field.text = "";
        win.refresh();
        // The Install tab is its page (ADR 0258): its own search finds the
        // list's apps and any package of the repositories.
        if (id === "install" && !Ui.menuPage.startsWith("install"))
            Ui.menuPage = "install";
        // So is System's grid (ADR 0340).
        if (id === "settings" && Ui.menuPage === "")
            Ui.menuPage = "settings";
    }
    // Ctrl+1 to Ctrl+4: the tab of that number (ADR 0342); true when one.
    function digitTab(key) {
        if (Ui.menuAlone || key < Qt.Key_1 || key > Qt.Key_9)
            return false;
        const at = MenuText.tabOfDigit(key - Qt.Key_0, Menu.tabs.length);
        if (at < 0)
            return false;
        Ui.keysShown = true;
        Ui.menuPage = "";
        win.showTab(Menu.tabs[at].id);
        return true;
    }
    // The System tab with no page and no words is System's page: the
    // words erased, System is back (review on #400). Settled after the
    // change, so a Back that leaves the tab is seen first.
    function settleSystem() {
        if (win.open && !Ui.menuAlone && Ui.menuPage === "" && field.text === "" && win.tab === "settings")
            Ui.menuPage = "settings";
    }
    // On a page (inside the card, or More themes in its own card):
    // Ctrl+1 to Ctrl+4 and Ctrl+Tab still move between the tabs (ADR
    // 0255, 0342; Greptile on #520).
    // Its caller calls Ui.key(event) first, as every key handler does.
    function pageTabKey(event) {
        if (Ui.menuPage === "")
            return;
        const ctrl = event.modifiers & Qt.ControlModifier;
        const tab = event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab;
        const back = event.key === Qt.Key_Backtab || (event.modifiers & Qt.ShiftModifier);
        // A picker takes Tab through PickerKeys (ADR 0342).
        if (Ui.menuAlone)
            return;
        if (ctrl && win.digitTab(event.key)) {
            win.goZone("search");
            event.accepted = true;
            return;
        }
        if (!ctrl || !tab)
            return;
        Ui.menuPage = "";
        win.stepTab(back ? -1 : 1);
        win.goZone("search");
        event.accepted = true;
    }
    function stepTab(step) {
        const n = Menu.tabs.length;
        const at = Menu.tabs.findIndex(t => t.id === win.tab);
        win.showTab(Menu.tabs[(at + step + n) % n].id);
    }
    // A key as the menu names it (ADR 0255), "" for any other.
    function keyName(event) {
        switch (event.key) {
        case Qt.Key_Tab:
            return event.modifiers & Qt.ShiftModifier ? "backtab" : "tab";
        case Qt.Key_Backtab:
            return "backtab";
        case Qt.Key_Left:
            return "left";
        case Qt.Key_Right:
            return "right";
        case Qt.Key_Up:
            return "up";
        case Qt.Key_Down:
            return "down";
        case Qt.Key_Home:
            return "home";
        case Qt.Key_End:
            return "end";
        case Qt.Key_Return:
        case Qt.Key_Enter:
            return "enter";
        case Qt.Key_Space:
            return "space";
        case Qt.Key_Escape:
            return "escape";
        default:
            return "";
        }
    }
    // A key that types: it goes to the search field from anywhere.
    function types(event) {
        return event.text !== "" && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
    }
    // The tab the strip stands for: the one shown, or a page's own.
    function shownTab() {
        return Math.max(0, Menu.tabs.findIndex(t => t.id === (Ui.menuPage === "" ? win.tab : win.pageTab)));
    }
    // The page open inside the card, if any.
    function pageItem() {
        return Ui.menuPage === "catalog" ? catalogView.item : Ui.menuPage === "clipboard" ? clipboardView.item : Ui.menuPage === "emoji" ? emojiView.item : Ui.menuPage === "symbols" ? symbolsView.item : Ui.menuPage === "settings" ? systemView.item : Ui.menuPage === "bar" ? barView.item : Ui.menuPage === "fonts" ? fontsView.item : Ui.menuPage.startsWith("syslist:") ? sysListView.item : Ui.menuPage === "appearance" ? appearance.item : Ui.menuPage === "keyboard" ? keyboardView.item : Ui.menuPage === "pointer" ? pointerView.item : Ui.menuPage === "channel" ? channelView.item : Ui.menuPage === "layouts" ? layoutsView.item : Ui.menuPage === "defaults" ? defaultsView.item : Ui.menuPage.startsWith("install") ? installView.item : null;
    }
    // The keys go to a place of the menu (ADR 0255).
    function goZone(z) {
        Ui.keysShown = true;
        if (z === "rail") {
            win.railAt = win.shownTab();
            win.zone = "rail";
            const t = railTabs.itemAt(win.railAt);
            if (t)
                t.forceActiveFocus();
            return;
        }
        win.zone = z;
        const page = win.pageItem();
        if (page)
            page.forceActiveFocus();
        else
            field.input.forceActiveFocus();
    }
    // Enter or Space on the chosen entry.
    function activate() {
        if (win.home)
            win.enterHome();
        else
            win.enter(win.results[win.current]);
    }
    function applyZone(act) {
        if (act.zone !== undefined) {
            win.goZone(act.zone);
        } else if (act.rail !== undefined) {
            win.railAt = act.rail;
            const t = railTabs.itemAt(act.rail);
            if (t)
                t.forceActiveFocus();
        } else if (act.pick !== undefined) {
            Ui.menuPage = "";
            win.showTab(Menu.tabs[act.pick].id);
            win.goZone("body");
        } else if (act.activate)
            win.activate();
    }
    // Back from a page inside the card to the menu's search.
    function closePage() {
        // Alone, back is away: the page was all that opened.
        if (Ui.menuAlone) {
            Ui.launcherOpen = false;
            return;
        }
        // Back from a page System opened (Appearance, Keyboard, Default
        // apps, Bar, its lists): System again (review on #400).
        if (Ui.menuFrom === "settings" && Ui.menuPage !== "settings") {
            // Channel lives in the Updates list (ADR 0374): back is there.
            Ui.menuPage = Ui.menuPage === "channel" ? "syslist:updates" : "settings";
            return;
        }
        Ui.menuPage = "";
        // Back from the Install tab's page or System's: home, not an
        // empty tab.
        if (win.tab === "install" || win.tab === "settings")
            win.showTab("apps");
        win.zone = "search";
        field.input.forceActiveFocus();
    }
    // A key on a tab of the strip.
    function railKey(event) {
        // Alone, the strip is hidden: never its keys (review on #389).
        if (Ui.menuAlone)
            return;
        const name = win.keyName(event);
        const ctrl = event.modifiers & Qt.ControlModifier;
        Ui.keysShown = true;
        if (ctrl && (name === "tab" || name === "backtab")) {
            Ui.menuPage = "";
            win.stepTab(name === "backtab" ? -1 : 1);
            win.goZone("rail");
            event.accepted = true;
            return;
        }
        const who = MenuText.keyOwner({
            name: MenuText.screenArrow(name, Ui.rightToLeft),
            page: Ui.menuPage !== "",
            types: win.types(event),
            erases: event.key === Qt.Key_Backspace,
            ctrl: !!ctrl,
            alt: !!(event.modifiers & Qt.AltModifier),
            zone: "rail",
            rail: win.railAt,
            tabs: Menu.tabs.length,
            atStart: false
        });
        if (who.owner === "close")
            Ui.launcherOpen = false;
        else if (who.owner === "zone")
            win.applyZone(who.act);
        else if (who.owner === "type")
            win.searchFromStrip(event, who.closePage);
        else
            return;
        event.accepted = true;
    }
    // A key that types, or Backspace, on the strip edits the search field
    // and the keys go there with it; a page open inside the card closes
    // first, so the words are searched (ADR 0255).
    function searchFromStrip(event, closePage) {
        // Typing on the strip leaves the page for the search, whole, not
        // one level back (review on #400).
        if (closePage && Ui.menuAlone)
            win.closePage();
        else if (closePage)
            Ui.menuPage = "";
        win.goZone("search");
        if (win.types(event))
            field.input.insert(field.input.cursorPosition, event.text);
        else if (field.text !== "")
            field.input.remove(field.text.length - 1, field.text.length);
    }
    function enter(it) {
        if (!it || it.kind === "Header")
            return;
        if (it.kind === "Calc") {
            Quickshell.execDetached(["wl-copy", "--", MenuText.calcCopy(MenuText.calc(field.text))]);
            Ui.launcherOpen = false;
        } else if (it.kind === "Command") {
            LiveSettings.apply(it.command);
            Ui.launcherOpen = false;
        } else
            Menu.open(it);
    }
    // ADR 0306: a setting found, Shift+Enter: its panel, by name.
    function openPanel(name) {
        Ui.launcherOpen = false;
        Ui.open(name);
    }
    // A live tile, opened: its panel, or the Themes room (ADR 0251).
    function openTile(id) {
        if (id === "theme") {
            Ui.themes();
            return;
        }
        Ui.launcherOpen = false;
        Ui.open(id === "sound" ? "sound" : id === "battery" ? "battery" : "wifi");
    }
    // The home's first row: the apps used most, then All apps.
    readonly property int rowA: frequent.length + 1
    // On a narrow screen the home's rows shrink to fit, never clipped:
    // the app tiles are 92 wide with 10 between, the live tiles 172 (Sound
    // 260) with 12 between; never under 60% of that.
    readonly property real fitA: MenuText.fit(content.width, 92, rowA, 10, 0.6)
    // ADR 0372: the live tiles fit inside the room with a pixel to spare
    // on each side, so the outer tiles' hairlines are never clipped.
    readonly property real fitB: MenuText.fit(content.width - 4, (172 * (tiles.length - 1) + 260) / tiles.length, tiles.length, 12, 0.6)
    function enterHome() {
        const f = win.frequent.length;
        // The tiles can change while the menu is open (a battery comes or
        // goes): never past the last one.
        win.homeAt = Math.min(win.homeAt, win.rowA + win.tiles.length - 1);
        if (win.homeAt < f)
            win.enter(win.frequent[win.homeAt]);
        else if (win.homeAt === f)
            win.showTab("apps", true);
        else
            win.openTile(win.tiles[win.homeAt - win.rowA]);
    }
    function setVolume(v) {
        if (!win.sink || !win.sink.audio)
            return;
        win.sink.audio.muted = false;
        win.sink.audio.volume = Math.max(0, Math.min(1, v));
    }
    // One level back: the app grid to the home, another tab to Apps.
    function up() {
        if (win.allApps) {
            win.showTab("apps");
            return true;
        }
        if (win.tab !== "apps") {
            win.showTab("apps");
            return true;
        }
        return false;
    }
    // The live word beside an entry in a tab.
    function hint(id) {
        // Found by reading what was typed as the keys pressed on another
        // layout (ADR 0303): say so, quietly. One of the user's own layouts
        // is named; any other is only "Other layout", since several give
        // the same reading.
        const how = win.searching ? Menu.why[id] : undefined;
        if (how !== undefined && how.indexOf("keys:") === 0) {
            const l = how.slice(5);
            return Menu.mine.indexOf(l) >= 0 ? Keyboard.shortOf(l.split("(")[0]) + " keys" : "Other layout";
        }
        switch (id) {
        case "panel:wifi":
            return Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : "Off";
        case "panel:battery":
            return Status.battery ? Status.battery.percent + "%" : "";
        case "panel:display":
            return Status.brightness !== null ? Status.brightness + "%" : "";
        case "toggle:dnd":
            return Status.dnd ? "On" : "Off";
        case "toggle:night":
            return Status.nightLight ? "On" : "Off";
        case "toggle:glass":
            return !Appearance.glassHere ? "Needs a GPU" : Appearance.glass ? "On" : "Off";
        case "toggle:rounded":
            return Appearance.choice.rounded === true ? "On" : "Off";
        case "shell:themes":
            return MenuText.themeName(Theme.data.name);
        case "menu:keyboard":
            return Keyboard.currentShort;
        case "menu:channel":
            return MenuText.channelName(Channel.channel);
        default:
            return "";
        }
    }
    // The IPC's `menu <group>` while the menu is open: that group's tab.
    Connections {
        target: Ui
        // SUPER+V or SUPER+. while a tab of the strip has the keys: the
        // strip hides, so the keys go to the page (review on #389).
        function onMenuAloneChanged() {
            if (!Ui.menuAlone)
                return;
            win.zone = "body";
            const page = win.pageItem();
            if (page && page.focusField)
                page.focusField();
        }
        function onMenuGroupChanged() {
            if (!win.open || Ui.menuGroup === "")
                return;
            win.showTab(Menu.tabOf(Ui.menuGroup), Ui.menuGroup === "apps");
        }
    }
    onOpenChanged: if (open) {
        win.opening = true;
        win.frequent = MenuText.frequent(Menu.items.filter(it => it.kind === "App"), Menu.used, Math.floor(Date.now() / 1000), 6);
        const g = Ui.menuGroup;
        win.tab = g !== "" && Menu.tabOf(g) !== "" ? Menu.tabOf(g) : "apps";
        win.allApps = g === "apps";
        if (win.tab === "install" && Ui.menuPage === "")
            Ui.menuPage = "install";
        if (win.tab === "settings" && Ui.menuPage === "")
            Ui.menuPage = "settings";
        win.homeAt = 0;
        win.zone = "search";
        // The keys' ring and hints show once a key moves (ADR 0208).
        Ui.keysShown = false;
        Ui.lastPointer = Qt.point(-1, -1);
        field.text = "";
        refresh();
        // A page the menu opens on (Appearance, Keyboard) keeps the keys.
        Qt.callLater(() => {
            if (Ui.menuPage === "")
                field.input.forceActiveFocus();
        });
        // The view the reset chose is set at once (ADR 0345); later moves fade.
        Qt.callLater(() => win.opening = false);
    }

    // The menu opens at once (ADR 0345, Saman): no reveal. The card and the
    // dim are whole on the first frame after the key, and Hyprland does not
    // fade the layer in (look.lua: no_anim on simurvan-menu).

    // tests/menu_perf_test.sh: the first frame after opening.
    PerfProbe {
        name: "menu"
        armed: win.open
    }

    // The desktop, only lightly dimmed; a click on it closes the menu.
    Rectangle {
        id: dim
        visible: win.open
        anchors.fill: parent
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.22 : 0.14)
        MouseArea {
            anchors.fill: parent
            onClicked: Ui.launcherOpen = false
        }
    }

    // More themes (ADR 0420): a card of its own, about three quarters of
    // the screen it opens on, never smaller than the menu nor larger than
    // a wide screen needs; the menu's own card keeps its size.
    Surface {
        id: catalogCard
        visible: win.open && Ui.menuPage === "catalog"
        PointerWatch {}
        width: Math.max(Math.min(980, win.width - 64), Math.min(Math.round(win.width * 0.75), 1760))
        height: Math.max(Math.min(600, win.height - 96), Math.min(Math.round(win.height * 0.75), 1100))
        anchors.centerIn: parent
        LayoutMirroring.enabled: Ui.rightToLeft
        LayoutMirroring.childrenInherit: true
        MouseArea {
            anchors.fill: parent
        }
        Keys.onPressed: event => {
            Ui.key(event);
            win.pageTabKey(event);
        }
        Loader {
            id: catalogView
            anchors.fill: parent
            anchors.margins: 28
            active: Ui.menuPage === "catalog" && win.onThisScreen
            visible: active
            sourceComponent: CatalogView {
                focus: true
                avail: catalogView.height
                onBack: win.closePage()
                Component.onCompleted: focusField()
            }
        }
    }

    Surface {
        id: card
        visible: win.open && Ui.menuPage !== "catalog"
        // ADR 0346: a real pointer move hands the light back.
        PointerWatch {}
        // Alone (SUPER+V, SUPER+.), the page without the strip of tabs.
        width: Math.min(Ui.menuAlone ? 876 : 980, win.width - 64)
        height: Math.min(600, win.height - 96)
        anchors.centerIn: parent
        LayoutMirroring.enabled: Ui.rightToLeft
        LayoutMirroring.childrenInherit: true
        MouseArea {
            anchors.fill: parent
        }

        // The strip of tabs on the starting edge.
        Item {
            id: rail
            visible: !Ui.menuAlone
            width: visible ? 104 : 0
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            // A tone deeper than the card: depth from tones, not lines.
            // With Rounded corners (ADR 0371) its outer corners follow the
            // card's, on whichever side the strip stands.
            Rectangle {
                anchors.fill: parent
                color: Theme.base
                opacity: 0.55
                topLeftRadius: Ui.rightToLeft ? 0 : Theme.radiusOuter
                bottomLeftRadius: Ui.rightToLeft ? 0 : Theme.radiusOuter
                topRightRadius: Ui.rightToLeft ? Theme.radiusOuter : 0
                bottomRightRadius: Ui.rightToLeft ? Theme.radiusOuter : 0
            }
            Column {
                anchors.centerIn: parent
                spacing: 10
                Repeater {
                    id: railTabs
                    model: Menu.tabs
                    MenuTab {
                        required property var modelData
                        required property int index
                        icon: modelData.icon
                        title: modelData.title
                        active: Ui.menuPage === "" ? win.tab === modelData.id : modelData.id === win.pageTab
                        ring: win.zone === "rail" && win.railAt === index
                        onPicked: {
                            Ui.menuPage = "";
                            win.showTab(modelData.id);
                            win.zone = Ui.menuPage !== "" ? "body" : "search";
                            if (Ui.menuPage === "")
                                field.input.forceActiveFocus();
                        }
                        // Reached by Tab from a page, too (ADR 0255).
                        onActiveFocusChanged: if (activeFocus) {
                            win.zone = "rail";
                            win.railAt = index;
                        }
                        Keys.onPressed: event => {
                            Ui.key(event);
                            win.railKey(event);
                        }
                    }
                }
            }
            Rectangle {
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: 1
                color: Theme.border
                opacity: 0.7
            }
        }

        Item {
            id: content
            anchors.left: rail.right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.leftMargin: 36
            anchors.rightMargin: 36
            clip: true
            // On a page inside the card: Ctrl+Tab and Ctrl+Shift+Tab still
            // move between the tabs (ADR 0255).
            Keys.onPressed: event => {
                Ui.key(event);
                win.pageTabKey(event);
            }

            // Appearance, Keyboard, Default apps and Install, inside the
            // card (ADR 0195, 0227, 0259, 0234). Each built only while it is open.
            // The shell's scrolling column: it follows the keyboard's focus,
            // so a control chosen below the card's edge scrolls into view.
            // The pickers (ADR 0342): SUPER+V and SUPER+. open the card
            // alone, their three tabs over it; Tab goes to the next.
            PickerKeys {
                active: win.open && Ui.menuAlone && MenuText.pickers.indexOf(Ui.menuPage) >= 0
            }
            Row {
                id: pickerTabs
                visible: Ui.menuAlone
                anchors.top: parent.top
                anchors.topMargin: 20
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 4
                Repeater {
                    model: [["clipboard", "Clipboard", "clipboard"], ["emoji", "Emoji", "smile"], ["symbols", "Symbols", "type"]]
                    Rectangle {
                        id: ptab
                        required property var modelData
                        readonly property bool on: Ui.menuPage === ptab.modelData[0]
                        width: ptabRow.implicitWidth + 28
                        height: 34
                        radius: Math.min(height / 2, Theme.radiusPill)
                        color: ptab.on ? Theme.accentSoft : (ptabMouse.containsMouse && !Ui.keysShown) ? Qt.alpha(Theme.text, 0.06) : "transparent"
                        Accessible.role: Accessible.PageTab
                        Accessible.name: ptab.modelData[1]
                        Accessible.selected: ptab.on
                        Row {
                            id: ptabRow
                            anchors.centerIn: parent
                            spacing: 7
                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: ptab.modelData[2]
                                size: 15
                                color: ptab.on ? Theme.accent : Theme.subtext
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: ptab.modelData[1]
                                strong: ptab.on
                                color: ptab.on ? Theme.text : Theme.subtext
                            }
                        }
                        MouseArea {
                            id: ptabMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Ui.menuPage = ptab.modelData[0]
                        }
                    }
                }
            }
            ScrollList {
                id: pageScroll
                anchors.fill: parent
                // ADR 0297, 0372: room each side for a row's light, which
                // stands rowBleed out from the row, and a pixel more; the
                // menu's clip would cut its edges otherwise (an open box).
                bleed: Theme.rowRoom
                anchors.topMargin: Ui.menuAlone ? 70 : 24
                anchors.bottomMargin: 20
                visible: Ui.menuPage !== ""
                maxHeight: height
                spacing: 0
                topInset: Ui.menuPage === "appearance" && appearance.item ? appearance.item.pinnedHeight : 0
                Loader {
                    id: appearance
                    width: parent.width
                    active: Ui.menuPage === "appearance"
                    visible: active
                    sourceComponent: AppearanceView {
                        focus: true
                        viewTop: pageScroll.contentY
                        onBack: win.closePage()
                        // Esc closes the whole menu (ADR 0342).
                        Keys.onEscapePressed: Ui.launcherOpen = false
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                Loader {
                    id: keyboardView
                    width: parent.width
                    active: Ui.menuPage === "keyboard" && win.onThisScreen
                    visible: active
                    sourceComponent: KeyboardView {
                        focus: true
                        onBack: win.closePage()
                    }
                }
                Loader {
                    id: pointerView
                    width: parent.width
                    active: Ui.menuPage === "pointer" && win.onThisScreen
                    visible: active
                    sourceComponent: PointerView {
                        focus: true
                        onBack: win.closePage()
                    }
                }
                Loader {
                    id: channelView
                    width: parent.width
                    active: Ui.menuPage === "channel" && win.onThisScreen
                    visible: active
                    sourceComponent: ChannelView {
                        focus: true
                        onBack: win.closePage()
                    }
                }
                Loader {
                    id: layoutsView
                    width: parent.width
                    active: Ui.menuPage === "layouts" && win.onThisScreen
                    visible: active
                    sourceComponent: LayoutsView {
                        focus: true
                        onBack: win.closePage()
                    }
                }
                Loader {
                    id: defaultsView
                    width: parent.width
                    active: Ui.menuPage === "defaults" && win.onThisScreen
                    visible: active
                    sourceComponent: DefaultsView {
                        focus: true
                        onBack: win.closePage()
                        // Install, searched for the kind (ADR 0258); its
                        // Back comes here again.
                        onInstall: words => {
                            Ui.installWords = words;
                            Ui.installBack = "defaults";
                            Ui.menuPage = "install";
                        }
                    }
                }
                Loader {
                    id: clipboardView
                    width: parent.width
                    active: Ui.menuPage === "clipboard" && win.onThisScreen
                    visible: active
                    sourceComponent: ClipboardView {
                        focus: true
                        avail: pageScroll.height
                        onBack: win.closePage()
                        Component.onCompleted: focusField()
                    }
                }
                Loader {
                    id: emojiView
                    width: parent.width
                    active: Ui.menuPage === "emoji" && win.onThisScreen
                    visible: active
                    sourceComponent: EmojiView {
                        focus: true
                        avail: pageScroll.height
                        onBack: win.closePage()
                        Component.onCompleted: focusField()
                    }
                }
                Loader {
                    id: symbolsView
                    width: parent.width
                    active: Ui.menuPage === "symbols" && win.onThisScreen
                    visible: active
                    sourceComponent: SymbolsView {
                        focus: true
                        avail: pageScroll.height
                        onBack: win.closePage()
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                // System (ADR 0340): its grid, the Bar page and its short
                // lists; back from a page of it is System again.
                Loader {
                    id: systemView
                    width: parent.width
                    active: Ui.menuPage === "settings" && win.onThisScreen
                    visible: active
                    sourceComponent: SystemView {
                        focus: true
                        onBack: win.closePage()
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                Loader {
                    id: barView
                    width: parent.width
                    active: Ui.menuPage === "bar" && win.onThisScreen
                    visible: active
                    sourceComponent: BarView {
                        focus: true
                        onBack: win.closePage()
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                // Fonts (ADR 0339): one list, a tick for the system font.
                Loader {
                    id: fontsView
                    width: parent.width
                    active: Ui.menuPage === "fonts" && win.onThisScreen
                    visible: active
                    sourceComponent: FontsView {
                        focus: true
                        onBack: win.closePage()
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                Loader {
                    id: sysListView
                    width: parent.width
                    active: Ui.menuPage.startsWith("syslist:") && win.onThisScreen
                    visible: active
                    sourceComponent: SysListView {
                        focus: true
                        list: Ui.menuPage.slice(8)
                        onBack: win.closePage()
                        Component.onCompleted: forceActiveFocus()
                    }
                }
                Loader {
                    id: installView
                    width: parent.width
                    active: Ui.menuPage.startsWith("install") && win.onThisScreen
                    visible: active
                    sourceComponent: InstallView {
                        focus: true
                        section: Ui.menuPage.indexOf(":") > 0 ? Ui.menuPage.slice(Ui.menuPage.indexOf(":") + 1) : ""
                        // Opened from another page (Default apps): back there.
                        onBack: {
                            if (Ui.installBack !== "") {
                                Ui.menuPage = Ui.installBack;
                                Ui.installBack = "";
                            } else
                                win.closePage();
                        }
                        // Opened: the keys in its search field.
                        Component.onCompleted: focusField()
                    }
                }
            }

            // The head (ADR 0372): the search field alone, nothing to read
            // before it (the strip already says which tab this is). The
            // same height on every tab, so nothing under it moves when the
            // tab changes.
            Item {
                id: head
                visible: Ui.menuPage === ""
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 96
                Rectangle {
                    id: pill
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    anchors.topMargin: 28
                    width: Math.min(480, parent.width)
                    height: 46
                    radius: Math.min(height / 2, Theme.radiusPill)
                    color: Theme.raised
                    // The keyboard's ring while the keys are here (ADR
                    // 0255); a softer line while typing with no key moved.
                    border.width: win.zone === "search" && (win.searching || Ui.keysShown) ? (Ui.keysShown ? 2 : 1) : 0
                    border.color: Ui.keysShown ? Theme.accent : Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55)
                    Icon {
                        id: lens
                        anchors.left: parent.left
                        anchors.leftMargin: 16
                        anchors.verticalCenter: parent.verticalCenter
                        name: "search"
                        size: 19
                        weight: 2
                        color: Theme.accent
                    }
                    Field {
                        id: field
                        // The field took the keys back (a click, a page
                        // closed): the strip no longer has them.
                        Connections {
                            target: field.input
                            function onActiveFocusChanged() {
                                if (field.input.activeFocus && win.zone === "rail")
                                    win.zone = "search";
                            }
                        }
                        anchors.left: lens.right
                        anchors.leftMargin: 2
                        anchors.right: count.left
                        anchors.verticalCenter: parent.verticalCenter
                        placeholder: win.tab === "apps" ? "Search apps, settings and actions" : "Search everything"
                        plain: true
                        forwardKeys: [keys]
                        onTextChanged: {
                            win.refresh();
                            Qt.callLater(win.settleSystem);
                        }
                        onAccepted: win.activate()
                    }
                    Label {
                        id: count
                        anchors.right: parent.right
                        anchors.rightMargin: 18
                        anchors.verticalCenter: parent.verticalCenter
                        // How many matched, not counting the section headers;
                        // nothing at rest (ADR 0217).
                        readonly property int found: MenuText.found(win.results)
                        text: win.searching && found > 0 ? String(found) : ""
                        font.features: {
                            "tnum": 1
                        }
                        small: true
                        color: Theme.muted
                    }
                }
            }

            Item {
                id: keys
                Keys.onPressed: event => {
                    Ui.key(event);
                    const rows = win.results;
                    const n = rows.length;
                    const ctrl = event.modifiers & Qt.ControlModifier;
                    const shift = event.modifiers & Qt.ShiftModifier;
                    const alt = event.modifiers & Qt.AltModifier;
                    const empty = field.text === "";
                    const k = event.key;
                    const name = win.keyName(event);
                    if (name !== "")
                        Ui.keysShown = true;
                    // The tabs: Ctrl+Tab and Ctrl+Shift+Tab.
                    if (ctrl && (k === Qt.Key_Tab || k === Qt.Key_Backtab)) {
                        win.stepTab(k === Qt.Key_Backtab || shift ? -1 : 1);
                        event.accepted = true;
                        return;
                    }
                    // Ctrl+1 to Ctrl+4: a tab by its number (ADR 0342).
                    if (ctrl && !alt && win.digitTab(k)) {
                        event.accepted = true;
                        return;
                    }
                    // Alt+1 to Alt+6: the apps used most, at home.
                    if (alt && win.home && k >= Qt.Key_1 && k <= Qt.Key_6) {
                        const it = win.frequent[k - Qt.Key_1];
                        if (!it)
                            return;
                        win.enter(it);
                        event.accepted = true;
                        return;
                    }
                    // ADR 0306: the row of a setting found answers its keys
                    // first: Left and Right move it, Enter flips a switch,
                    // Shift+Enter opens its panel.
                    const found = win.searching && !win.home && !win.appGrid && Ui.menuPage === "" ? rows[win.current] : undefined;
                    const control = found ? MenuText.controlOf(found.id) : null;
                    if (control !== null && LiveSettings.has(control)) {
                        const does = MenuText.controlKey({
                            control: control,
                            name: name,
                            shift: !!shift,
                            zone: win.zone,
                            caretAtEnd: field.input.cursorPosition === field.text.length,
                            selected: field.input.selectionStart !== field.input.selectionEnd,
                            rtl: Ui.rightToLeft
                        });
                        if (does !== null && !ctrl && !alt) {
                            if (does.step !== undefined)
                                LiveSettings.step(control, does.step);
                            else if (does.flip)
                                LiveSettings.flip(control.what);
                            else if (does.open)
                                win.openPanel(does.open);
                            event.accepted = true;
                            return;
                        }
                    }
                    // The arrows as the screen draws them (ADR 0255): in a
                    // right-to-left menu the rows are mirrored.
                    const arrow = MenuText.screenArrow(name, Ui.rightToLeft);
                    const a = win.rowA;
                    const b = win.tiles.length;
                    const onSound = win.home && win.homeAt >= a && win.tiles[win.homeAt - a] === "sound";
                    // The Sound tile's slider takes Left and Right (it is
                    // drawn left to right in every language), Space mutes.
                    const slider = onSound && win.zone === "body" && (name === "left" || name === "right" || name === "space");
                    const who = MenuText.keyOwner({
                        name: arrow,
                        page: Ui.menuPage !== "",
                        types: win.types(event),
                        erases: k === Qt.Key_Backspace,
                        slider: slider,
                        ctrl: !!ctrl,
                        alt: !!alt,
                        zone: win.zone,
                        rail: win.railAt,
                        tabs: Menu.tabs.length,
                        atStart: win.home ? MenuText.homeAtStart(win.homeAt, a) : !win.appGrid
                    });
                    if (who.owner === "close") {
                        Ui.launcherOpen = false;
                        event.accepted = true;
                        return;
                    }
                    if (who.owner === "zone") {
                        win.applyZone(who.act);
                        event.accepted = true;
                        return;
                    }
                    // Typing: the keys are back in the search field.
                    if (who.owner === "type") {
                        win.zone = "search";
                        return;
                    }
                    // Home: the arrows move over the tiles; a chosen slider
                    // takes Left and Right.
                    if (win.home) {
                        const key = arrow === "left" || arrow === "right" || arrow === "up" || arrow === "down" ? arrow : "";
                        if (onSound && (name === "left" || name === "right") && win.sink && win.sink.audio) {
                            win.setVolume(win.sink.audio.volume + (name === "right" ? 0.05 : -0.05));
                        } else if (slider && name === "space") {
                            if (win.sink && win.sink.audio)
                                win.sink.audio.muted = !win.sink.audio.muted;
                        } else if (key !== "") {
                            win.homeAt = MenuText.homeMove(win.homeAt, a, b, key);
                        } else if (ctrl && k === Qt.Key_J)
                            win.homeAt = Math.min(a + b - 1, win.homeAt + 1);
                        else if (ctrl && k === Qt.Key_K)
                            win.homeAt = Math.max(0, win.homeAt - 1);
                        else
                            return;
                        win.zone = "body";
                        event.accepted = true;
                        return;
                    }
                    // The apps grid: arrows move in two directions; Left from
                    // the first column goes back.
                    if (win.appGrid) {
                        const cols = grid.columns;
                        const key = arrow === "left" || arrow === "right" || arrow === "up" || arrow === "down" ? arrow : "";
                        if (key !== "") {
                            const to = MenuText.gridMove(win.current, n, cols, key);
                            if (to < 0)
                                win.up();
                            else
                                win.current = to;
                        } else if (k === Qt.Key_Backspace && empty) {
                            win.up();
                        } else if (ctrl && k === Qt.Key_J)
                            win.current = Math.min(n - 1, win.current + 1);
                        else if (ctrl && k === Qt.Key_K)
                            win.current = Math.max(0, win.current - 1);
                        else
                            return;
                        win.zone = win.appGrid ? "body" : "search";
                        grid.positionViewAtIndex(win.current, GridView.Contain);
                        event.accepted = true;
                        return;
                    }
                    if (empty && k === Qt.Key_Backspace) {
                        if (!win.up())
                            return;
                    } else if (k === Qt.Key_Down || (ctrl && k === Qt.Key_J))
                        win.current = MenuText.nextRow(rows, win.current, 1);
                    else if (k === Qt.Key_Up || (ctrl && k === Qt.Key_K))
                        win.current = MenuText.nextRow(rows, win.current, -1);
                    else if (k === Qt.Key_PageDown) {
                        let to = win.current;
                        for (let s = 0; s < 8; s++)
                            to = MenuText.nextRow(rows, to, 1);
                        win.current = to;
                    } else if (k === Qt.Key_PageUp) {
                        let to = win.current;
                        for (let s = 0; s < 8; s++)
                            to = MenuText.nextRow(rows, to, -1);
                        win.current = to;
                    } else
                        return;
                    if (k !== Qt.Key_Backspace)
                        win.zone = "body";
                    list.positionViewAtIndex(win.current, ListView.Contain);
                    event.accepted = true;
                }
            }

            // The body under the head: one of the home, the app grid or the
            // list, cross-faded on the render thread, never resized.
            Item {
                id: body
                visible: Ui.menuPage === ""
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: head.bottom
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 18

                // Home: the apps used most, a hairline, the live tiles.
                Item {
                    id: homeView
                    anchors.fill: parent
                    opacity: win.home ? 1 : 0
                    // Shown from the moment it is chosen; hidden once faded
                    // out (an animator sets opacity only when it ends).
                    visible: win.home || opacity > 0
                    Behavior on opacity {
                        enabled: !win.opening
                        OpacityAnimator {
                            duration: Theme.motionFast
                        }
                    }
                    // The two rows sit in the middle of the room under the
                    // head, whatever the screen.
                    Column {
                        anchors.centerIn: parent
                        anchors.verticalCenterOffset: -8
                        spacing: 24
                        Row {
                            id: mostUsed
                            anchors.horizontalCenter: parent.horizontalCenter
                            spacing: 10
                            Repeater {
                                model: win.frequent
                                AppTile {
                                    required property var modelData
                                    required property int index
                                    well: Math.round(92 * win.fitA) - 24
                                    icon: modelData.icon || ""
                                    title: modelData.title
                                    selected: win.homeAt === index && win.zone !== "rail"
                                    ring: selected && win.zone === "body"
                                    shortcut: String(index + 1)
                                    onPicked: win.enter(modelData)
                                    onPointed: win.pointHome(index)
                                }
                            }
                            // Every app, A to Z; also where a first start,
                            // with no apps used yet, begins.
                            AppTile {
                                well: Math.round(92 * win.fitA) - 24
                                glyph: "layout-grid"
                                title: "All apps"
                                selected: win.homeAt === win.frequent.length && win.zone !== "rail"
                                ring: selected && win.zone === "body"
                                onPicked: win.showTab("apps", true)
                                onPointed: win.pointHome(win.frequent.length)
                            }
                        }
                        Rectangle {
                            width: homeView.width
                            height: 1
                            color: Theme.border
                            opacity: 0.7
                        }
                        Row {
                            // On a whole pixel, so each tile's hairline
                            // falls on the screen's pixels (ADR 0372).
                            x: Math.round((parent.width - width) / 2)
                            spacing: 12
                            Repeater {
                                model: win.tiles
                                Loader {
                                    id: slot
                                    required property string modelData
                                    required property int index
                                    readonly property bool chosen: win.homeAt === win.rowA + index && win.zone !== "rail"
                                    readonly property bool ringed: chosen && win.zone === "body"
                                    sourceComponent: modelData === "sound" ? soundTile : modelData === "wifi" ? wifiTile : modelData === "battery" ? batteryTile : themeTile
                                }
                            }
                        }
                    }
                }

                // Apps, every one, as a grid of tiles A to Z.
                GridView {
                    id: grid
                    anchors.fill: parent
                    anchors.topMargin: 10
                    opacity: win.appGrid ? 1 : 0
                    visible: win.appGrid || opacity > 0
                    Behavior on opacity {
                        enabled: !win.opening
                        OpacityAnimator {
                            duration: Theme.motionFast
                        }
                    }
                    readonly property int columns: Math.max(4, Math.floor(width / 112))
                    cellWidth: Math.floor(width / columns)
                    cellHeight: 112
                    clip: true
                    model: win.appGrid ? win.results : []
                    boundsBehavior: Flickable.StopAtBounds
                    reuseItems: true
                    cacheBuffer: 224
                    delegate: Item {
                        id: app
                        required property var modelData
                        required property int index
                        width: grid.cellWidth
                        height: grid.cellHeight
                        AppTile {
                            anchors.horizontalCenter: parent.horizontalCenter
                            well: 58
                            icon: app.modelData.icon || ""
                            title: app.modelData.title
                            selected: app.index === win.current && win.zone !== "rail"
                            ring: selected && win.zone === "body"
                            onPicked: win.enter(app.modelData)
                            onPointed: win.pointAt(app.index)
                        }
                    }
                }

                // A tab's entries, or what was found, in sections.
                ListView {
                    id: list
                    anchors.fill: parent
                    anchors.topMargin: 6
                    opacity: !win.home && !win.appGrid ? 1 : 0
                    visible: (!win.home && !win.appGrid) || opacity > 0
                    Behavior on opacity {
                        enabled: !win.opening
                        OpacityAnimator {
                            duration: Theme.motionFast
                        }
                    }
                    clip: true
                    model: win.appGrid ? [] : win.results
                    boundsBehavior: Flickable.StopAtBounds
                    reuseItems: true
                    cacheBuffer: 240
                    // One light glides from row to row instead of rows
                    // switching on (render thread: the highlight's y).
                    // ADR 0346: it glides only once it stands on a row, so a
                    // fresh list never draws it sliding down from the top.
                    property bool glideOn: false
                    // The row under the pointer. ADR 0372: a real move over
                    // it makes it the chosen row, so the one light is the
                    // highlight on the chosen row, always.
                    property Item hoverRow: null
                    onCountChanged: {
                        glideOn = false;
                        Qt.callLater(() => list.glideOn = true);
                    }
                    highlightMoveDuration: list.glideOn ? Theme.motionFast : 0
                    highlightMoveVelocity: -1
                    highlightResizeDuration: 0
                    highlightResizeVelocity: -1
                    highlightFollowsCurrentItem: true
                    highlight: Item {
                        // ADR 0346: the keys' light is the pointer's glass,
                        // no raised fill and no ring; ADR 0372: the pointer
                        // moves the chosen row, so this is the one light.
                        // Drawn a pixel inside the row, so the list's clip
                        // never cuts its edge: a closed box at any scale.
                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: 1
                            color: Theme.cursorFill
                            radius: Theme.radiusSmall
                            border.width: 1
                            border.color: Theme.cursorEdge
                        }
                    }
                    delegate: Item {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool sel: index === win.current
                        readonly property bool header: modelData.kind === "Header"
                        readonly property bool isApp: modelData.kind === "App"
                        readonly property bool isSum: modelData.kind === "Calc"
                        // ADR 0311: a setting in plain words, named for what Enter does.
                        readonly property bool isCommand: modelData.kind === "Command"
                        width: list.width
                        height: header ? 36 : isSum ? 64 : 50
                        Accessible.role: header ? Accessible.Heading : Accessible.ListItem
                        Accessible.name: header ? modelData.title : isSum ? "Answer " + modelData.title : isCommand ? modelData.title + ", Enter does it" : modelData.title + ", " + modelData.kind

                        // A section's name over its rows, in sentence case,
                        // its count beside it in tabular figures.
                        Row {
                            visible: row.header
                            anchors.left: parent.left
                            anchors.leftMargin: 14
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 7
                            spacing: 8
                            Label {
                                text: row.header ? row.modelData.title : ""
                                font.pixelSize: Math.round(13 * Appearance.textScale)
                                font.weight: Font.DemiBold
                                color: Theme.subtext
                            }
                            Label {
                                text: row.header ? String(row.modelData.count) : ""
                                font.pixelSize: Math.round(13 * Appearance.textScale)
                                font.features: {
                                    "tnum": 1
                                }
                                color: Theme.muted
                            }
                        }
                        // An app's own icon, the shell's line icon for the
                        // rest, bare (ADR 0372): nothing drawn behind either.
                        Item {
                            id: mark
                            visible: !row.header
                            anchors.left: parent.left
                            anchors.leftMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            width: row.isSum ? 40 : 34
                            height: width
                            IconImage {
                                anchors.centerIn: parent
                                visible: row.isApp
                                implicitSize: 32
                                asynchronous: true
                                source: row.isApp ? Quickshell.iconPath(row.modelData.icon, "application-x-executable") : ""
                            }
                            Icon {
                                anchors.centerIn: parent
                                visible: !row.isApp
                                name: row.modelData.icon || ""
                                size: row.isSum ? 24 : 21
                                weight: 2
                                color: row.sel ? Theme.accent : Theme.subtext
                            }
                        }
                        Label {
                            visible: !row.header
                            anchors.left: mark.right
                            anchors.leftMargin: 14
                            anchors.right: right.left
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            horizontalAlignment: Text.AlignLeft
                            // The letters that matched, lit.
                            textFormat: win.searching && !row.isSum && !row.isCommand ? Text.StyledText : Text.PlainText
                            // ADR 0306: a row that is a setting is named for what it sets.
                            text: row.isCommand ? row.modelData.title : win.searching && !row.isSum ? MenuText.marked(win.query, live.control ? live.control.label : row.modelData.title, Theme.accent) : row.isSum ? "= " + row.modelData.title : row.modelData.title
                            font.pixelSize: Math.round((row.isSum ? 26 : 15) * Appearance.textScale)
                            font.weight: row.isSum ? Font.DemiBold : Font.Normal
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.text
                        }
                        // The live word for an entry; the selected row's own
                        // key (ADR 0196) teaches the key that skips the menu.
                        Row {
                            id: right
                            visible: !row.header
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8
                            // ADR 0306: a setting found answers with itself.
                            ResultControl {
                                id: live
                                anchors.verticalCenter: parent.verticalCenter
                                control: win.searching && !row.isSum && !row.header ? MenuText.controlOf(row.modelData.id) : null
                                selected: row.sel
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: !chord.visible && !live.visible && text !== ""
                                text: row.isCommand ? MenuText.commandNow(row.modelData.command, LiveSettings.now(row.modelData.command)) : row.isSum || row.header ? "" : win.hint(row.modelData.id)
                                font.pixelSize: Math.round(13 * Appearance.textScale)
                                font.features: {
                                    "tnum": 1
                                }
                                elide: Text.ElideLeft
                                width: Math.min(implicitWidth, 160)
                                color: row.sel ? Theme.subtext : Theme.muted
                            }
                            KeyChord {
                                id: chord
                                readonly property var action: row.isApp || row.isSum || row.isCommand || row.header ? null : Actions.byId(row.modelData.id)
                                anchors.verticalCenter: parent.verticalCenter
                                visible: row.sel && action !== null && action.key !== undefined && !live.visible
                                keys: visible ? action.key : []
                                quiet: true
                            }
                        }
                        HoverHandler {
                            id: rowHover
                            enabled: !row.header
                            cursorShape: Qt.PointingHandCursor
                            onHoveredChanged: if (hovered)
                                list.hoverRow = row
                            else if (list.hoverRow === row)
                                list.hoverRow = null
                        }
                        // ADR 0372: a real pointer move over the row makes
                        // it the chosen one (one light: the list's
                        // highlight), also a move inside it after the keys
                        // chose another; a row sliding under a still
                        // pointer is not chosen.
                        Connections {
                            target: Ui
                            enabled: rowHover.hovered
                            function onRealMove() {
                                if (!Ui.keysShown)
                                    win.pointAt(row.index);
                            }
                        }
                        TapHandler {
                            id: rowTap
                            enabled: !row.header
                            // A tap on the row's live control works the
                            // control only (ADR 0306): this handler sees it
                            // too, passively, and must not run the entry.
                            onTapped: eventPoint => {
                                const p = live.mapFromItem(rowTap.parent, eventPoint.position.x, eventPoint.position.y);
                                if (MenuText.rowTapActs(live.visible, p.x, p.y, live.width, live.height))
                                    win.enter(row.modelData);
                            }
                        }
                    }
                }

                // Nothing found: say so, and what does work.
                Column {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    y: 40
                    visible: win.searching && win.results.length === 0
                    spacing: 8
                    Label {
                        width: parent.width
                        text: "Nothing matches “" + field.text + "”."
                        font.pixelSize: Math.round(16 * Appearance.textScale)
                        horizontalAlignment: Text.AlignHCenter
                    }
                }
            }
        }
    }

    // The tab lit while a page inside the card is open.
    readonly property string pageTab: MenuText.pickers.indexOf(Ui.menuPage) >= 0 ? "" : Ui.menuPage.startsWith("install") ? "install" : Ui.menuPage === "" ? "" : "settings"

    Component {
        id: wifiTile
        LiveTile {
            readonly property var w: Status.wifi
            implicitWidth: Math.round(172 * win.fitB)
            icon: w && w.enabled ? "wifi" : "wifi-off"
            title: "Wi-Fi"
            on: !!(w && w.enabled && w.ssid)
            value: !w || !w.enabled ? "Off" : w.ssid ? w.ssid : "Not connected"
            selected: parent && parent.chosen
            ring: parent && parent.ringed
            onPointed: if (parent)
                win.pointHome(win.rowA + parent.index)
            onPicked: win.openTile("wifi")
        }
    }
    Component {
        id: soundTile
        LiveTile {
            id: st
            readonly property var audio: win.sink ? win.sink.audio : null
            implicitWidth: Math.round(260 * win.fitB)
            icon: audio && audio.muted ? "volume-x" : "volume"
            title: audio ? "Sound · " + Math.round(audio.volume * 100) + "%" : "Sound"
            on: !!(audio && !audio.muted)
            selected: parent && parent.chosen
            ring: parent && parent.ringed
            onPointed: if (parent)
                win.pointHome(win.rowA + parent.index)
            onPicked: win.openTile("sound")
            LineSlider {
                anchors.fill: parent
                value: st.audio ? st.audio.volume : 0
                muted: st.audio ? st.audio.muted : false
                onMoved: v => win.setVolume(v)
                onIconPressed: if (win.sink && win.sink.audio)
                    win.sink.audio.muted = !win.sink.audio.muted
            }
        }
    }
    Component {
        id: themeTile
        LiveTile {
            implicitWidth: Math.round(172 * win.fitB)
            icon: "brush"
            title: "Theme"
            value: MenuText.themeName(Theme.data.name)
            selected: parent && parent.chosen
            ring: parent && parent.ringed
            onPointed: if (parent)
                win.pointHome(win.rowA + parent.index)
            onPicked: win.openTile("theme")
        }
    }
    Component {
        id: batteryTile
        LiveTile {
            readonly property var b: Status.battery
            implicitWidth: Math.round(172 * win.fitB)
            icon: b && b.state === "charging" ? "battery-charging" : "zap"
            title: "Battery"
            on: !!(b && !b.low)
            value: b ? b.percent + "%" : ""
            selected: parent && parent.chosen
            ring: parent && parent.ringed
            onPointed: if (parent)
                win.pointHome(win.rowA + parent.index)
            onPicked: win.openTile("battery")
        }
    }
}
