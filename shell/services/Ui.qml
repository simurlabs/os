pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "BarOrder.js" as BarOrder

// Which panel is open. One panel at a time; the rail's switcher is separate
// so SUPER+P works while a panel is closed.
Singleton {
    id: root

    // "" (closed) or one of `pages`.
    property string page: ""
    // The keys at a panel's foot show only once the keyboard is in use
    // (ADR 0208): a panel opened by its key or from bar mode, or any key
    // pressed in it. A click opens it without them.
    property bool keysShown: false
    // ADR 0346: one light at a time. A real pointer move (its place in the
    // window changing, not a row sliding under a still pointer) hands the
    // light back to the pointer.
    property point lastPointer: Qt.point(-1, -1)
    // ADR 0372: said once a frame after a real pointer move, once every
    // HoverHandler has seen it, so the item under the pointer (and only
    // it: its listener is enabled while hovered) becomes the chosen one.
    // A row sliding under a still pointer says nothing.
    signal realMove
    function announceMove() {
        root.realMove();
    }
    function pointerMoved(p) {
        if (Math.abs(p.x - lastPointer.x) < 1 && Math.abs(p.y - lastPointer.y) < 1)
            return;
        const first = lastPointer.x < 0;
        lastPointer = Qt.point(p.x, p.y);
        if (!first) {
            keysShown = false;
            Qt.callLater(root.announceMove);
        }
    }
    // Every key handler in the shell calls this first (ADR 0346): a key
    // that moves hands the light to the keys whichever child takes it,
    // since a child that accepts a key hides it from every ancestor. One
    // comparison per key press, nothing per frame. `letters` is true where
    // h, j, k and l move too (no text field takes them there).
    // letters: the handler moves with h/j/k/l too (no text field takes them).
    // Ctrl+J/K moves the menu's lists, so it always counts (review on #405).
    function key(event, letters) {
        const k = event.key;
        if (k === Qt.Key_Left || k === Qt.Key_Right || k === Qt.Key_Up || k === Qt.Key_Down || k === Qt.Key_Tab || k === Qt.Key_Backtab || k === Qt.Key_Home || k === Qt.Key_End || k === Qt.Key_PageUp || k === Qt.Key_PageDown || letters === true && (k === Qt.Key_H || k === Qt.Key_J || k === Qt.Key_K || k === Qt.Key_L) || (event.modifiers & Qt.ControlModifier) && (k === Qt.Key_J || k === Qt.Key_K))
            keysShown = true;
    }
    // The page a sub-page returns to with Esc, or "" to close.
    property string parentPage: ""
    property bool switcher: false
    // A network to connect to when the Wi-Fi page opens (password prompt).
    property string wifiTarget: ""
    // The network asked about is an enterprise (802.1X) one: the Wi-Fi
    // page asks for a user name too (ADR 0187).
    property bool wifiEnterprise: false
    // The power panel's button the menu chose (ADR 0218): "logout",
    // "reboot", "firmware" or "poweroff"; it opens ready, Enter does it.
    property string powerAsk: ""
    // ADR 0227: the keyboard's settings live in the menu (Setup, Keyboard);
    // `typing` opens them on the list of languages (the bar's panel with
    // one layout, "Add a layout").
    property bool keyboardTyping: false
    function keyboardSettings(typing) {
        root.page = "";
        root.parentPage = "";
        root.switcher = false;
        root.keyboardTyping = typing === true;
        root.menuGroup = "setup";
        root.menuPage = "keyboard";
        root.launcherOpen = true;
    }

    // Every panel's one width and its height limit (ADR 0274); a sheet
    // keeps its own size.
    readonly property int panelWidth: 440
    readonly property int panelMaxHeight: 600
    readonly property var pages: ["wifi", "bluetooth", "sound", "display", "battery", "calendar", "power", "keys", "project", "keyboard", "media", "notifications", "updates", "about", "time", "firmware"]

    // ADR 0187: where each panel opens. The bar's cell for a page says
    // where its middle is on its screen ({ screen: x }); the panel opens
    // above it, so a panel always sits over what opened it, by click or by
    // key. A page with no cell (keys) opens in the middle.
    property var anchors: ({})
    function setAnchor(page, screenName, x) {
        const a = Object.assign({}, root.anchors);
        a[page] = Object.assign({}, a[page] || {});
        a[page][screenName] = x;
        root.anchors = a;
    }
    // The screen the open panel stands on: only that screen's bar marks
    // the cell open (ADR 0256). Set by the panel as it opens.
    property string panelScreen: ""
    // A panel with no cell of its own opens over its kin's: Monitors over
    // the display cell (brightness). The rest centre on the screen.
    readonly property var anchorKin: ({ "monitor": "display" })
    function anchorFor(page, screenName) {
        const a = root.anchors[page] || root.anchors[root.anchorKin[page] || ""];
        return a && a[screenName] !== undefined ? a[screenName] : -1;
    }

    // A bar cell's tip (ADR 0190) waits a moment the first time; once one
    // has shown, the next cell's shows at once while the pointer moves
    // along the bar, and the wait comes back a moment after the last tip
    // went away (ADR 0256).
    property bool tipWarm: false
    function tipShown() { tipCool.stop(); root.tipWarm = true; }
    function tipHidden() { tipCool.restart(); }
    Timer { id: tipCool; interval: 600; onTriggered: root.tipWarm = false }
    // A preview's stand-in for the pointer: the letter of the bar cell to
    // draw as hovered (SIMURVAN_DEBUG_HOVER=W); read once, empty in use.
    readonly property string debugHover: Quickshell.env("SIMURVAN_DEBUG_HOVER") || ""

    // Bar mode (ADR 0190): the bar holds the keyboard and every cell shows
    // its letter. SUPER+X; Esc, SUPER+X again or a click elsewhere ends it.
    property bool barMode: false

    // The Shelf (ADR 0341): the switches and the capture tools, out of the
    // bar until wanted. Open on one screen at a time; by the pointer (its
    // mark in the bar) or by SUPER+Comma, which gives it the keyboard.
    property bool shelfOpen: false
    property string shelfScreen: ""
    property bool shelfByKey: false
    function openShelf(screenName, byKey) {
        // The rooms close first, each by its own rule (the Themes room
        // puts the theme back, the Fingerprint room stops its read).
        root.closeRooms();
        root.page = "";
        root.switcher = false;
        root.launcherOpen = false;
        root.barMode = false;
        root.shelfScreen = screenName || "";
        root.shelfByKey = byKey === true;
        root.shelfOpen = true;
    }
    // The screen in use, by name: the focused one, else the first screen,
    // so a surface opened by a key is on exactly one screen, never all.
    function screenInUse() {
        if (Hyprland.focusedMonitor && Hyprland.focusedMonitor.name)
            return Hyprland.focusedMonitor.name;
        const all = Quickshell.screens;
        return all.length > 0 ? all[0].name : "";
    }
    function closeShelf() {
        root.shelfOpen = false;
        root.shelfByKey = false;
    }
    // SUPER+Comma: open on the screen in use, or close it if it is open.
    function toggleShelf(screenName) {
        if (root.shelfOpen && root.shelfByKey)
            root.closeShelf();
        else
            root.openShelf(screenName, true);
    }

    // Where the bar sits (ADR 0191, 0282): "bottom", "top", "left" or
    // "right". Dragged there with the mouse, Shift+arrows in bar mode, or
    // the menu; kept across restarts with the order of its cells.
    property string barEdge: "bottom"
    readonly property bool barOnTop: barEdge === "top"
    readonly property bool barVertical: barEdge === "left" || barEdge === "right"
    // How thick the bar is: its height along the top or the bottom, its
    // width on a side.
    readonly property int barThickness: Layers.bar.height || 32
    // The bar's look (ADR 0377): Strip, Float, Island, Capsule or Bare,
    // kept in the user's layer of the bar section ("style"), chosen on the
    // menu's Bar page. A choice shows at once and is let go once the
    // layers show it (or refuse it), as the clock's is.
    property string barStyleWanted: ""
    readonly property string barStyle: BarOrder.style(barStyleWanted !== "" ? barStyleWanted : Layers.bar.style)
    readonly property string barStyleKept: BarOrder.style(Layers.bar.style)
    onBarStyleKeptChanged: if (root.barStyleWanted === root.barStyleKept) root.barStyleWanted = ""
    function setBarStyle(name) {
        if (BarOrder.styles.indexOf(name) < 0) return;
        // The kept one again: nothing to wait for.
        root.barStyleWanted = name === root.barStyleKept ? "" : name;
        Layers.write("bar", u => Object.assign({}, u, { style: name }));
    }
    // A middle click on the bar's empty part: the next look, round.
    function nextBarStyle() {
        const all = BarOrder.styles;
        root.setBarStyle(all[(all.indexOf(root.barStyle) + 1) % all.length]);
    }
    Connections {
        target: Layers
        function onRefused(name) {
            if (name === "bar")
                root.barStyleWanted = "";
        }
    }
    // How far the bar stands off its edge, and how far it reaches into the
    // screen: what a popup by the bar keeps clear of.
    readonly property int barInset: BarOrder.inset(barStyle)
    readonly property int barReach: barThickness + barInset
    // A popup from a bar cell (a tip, a tray menu) opens toward the
    // desktop: this edge of the cell, and that way.
    readonly property int barInward: barEdge === "top" ? Edges.Bottom : barEdge === "left" ? Edges.Right : barEdge === "right" ? Edges.Left : Edges.Top
    // The popup's offset from the cell by `gap` toward the desktop.
    function barGapX(gap) { return barEdge === "left" ? gap : barEdge === "right" ? -gap : 0; }
    function barGapY(gap) { return barEdge === "top" ? gap : barEdge === "bottom" ? -gap : 0; }
    // The bar's cells in three zones (ADR 0282, BarOrder.js), moved by
    // dragging a cell along the bar.
    property var barOrder: BarOrder.normalize(null)
    readonly property string barStateFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/bar.json"
    function saveBar() {
        Quickshell.execDetached(["mkdir", "-p", root.barStateFile.replace(/\/[^\/]*$/, "")]);
        barStore.setText(JSON.stringify({ edge: root.barEdge, order: root.barOrder }) + "\n");
    }
    function setBarEdge(edge) {
        if (BarOrder.edges.indexOf(edge) < 0 || root.barEdge === edge) return;
        root.barEdge = edge;
        root.saveBar();
    }
    // A cell moved into a zone, before another cell ("" for the end).
    function moveBarCell(id, zone, beforeId) {
        const next = BarOrder.move(root.barOrder, id, zone, beforeId);
        if (BarOrder.same(next, root.barOrder)) return;
        root.barOrder = next;
        root.saveBar();
    }
    function resetBarOrder() {
        root.barOrder = BarOrder.normalize(null);
        root.saveBar();
    }
    FileView {
        id: barStore
        path: root.barStateFile
        printErrors: false
        atomicWrites: true
        onLoaded: {
            try {
                const o = JSON.parse(text());
                if (o && BarOrder.edges.indexOf(o.edge) >= 0) root.barEdge = o.edge;
                if (o && o.order) root.barOrder = BarOrder.normalize(o.order);
            } catch (e) {}
        }
    }
    function toggleBarMode() {
        root.page = "";
        root.switcher = false;
        root.launcherOpen = false;
        root.barMode = !root.barMode;
    }

    function open(name, from) {
        if (pages.indexOf(name) < 0) return;
        root.keysShown = root.barMode;
        root.lastPointer = Qt.point(-1, -1);
        root.barMode = false;
        root.switcher = false;
        root.parentPage = from || "";
        root.wallpapersOpen = false;
        root.themesOpen = false;
        root.page = name;
    }
    // ADR 0337: a screen whose card the Display panel opens on: a right
    // click on that screen's empty desktop.
    property string askScreen: ""
    function openScreen(name) {
        root.askScreen = name;
        if (root.page !== "display")
            open("display");
    }
    function toggle(name) {
        if (root.page === name) close();
        else open(name);
    }
    function back() {
        if (root.parentPage !== "") {
            root.page = root.parentPage;
            root.parentPage = "";
        } else {
            close();
        }
    }
    function close() {
        root.page = "";
        root.parentPage = "";
    }
    // The shell's reading direction (ADR 0245): the menu's tab strip sits
    // on the starting edge, the right one when this is on. The interface
    // is English today (ADR 0138); SIMURVAN_RTL=1 lays it out right to
    // left, which the previews use to check it.
    readonly property bool rightToLeft: Quickshell.env("SIMURVAN_RTL") === "1"
    // The launcher (ADR 0188). Panels close first: one surface at a time.
    property bool launcherOpen: false
    // A page inside the menu ("" is the search; "appearance").
    property string menuPage: ""
    // The Install page opened from another page (ADR 0259): the words it
    // searches at once, and the page its Back returns to.
    property string installWords: ""
    property string installBack: ""
    onMenuPageChanged: {
        if (!menuPage.startsWith("install") && menuPage !== "defaults") installBack = "";
        if (menuPage === "settings" || menuPage === "") menuFrom = "";
    }
    // "settings" while a page System opened is showing: back from it is
    // System, however the menu was opened (review on #400).
    property string menuFrom: ""
    // The kind of Default apps whose drawer opens with the page (System's
    // Default apps section, ADR 0344), used once; "" for none.
    property string defaultsKind: ""
    // System's section and row when it opened a page, so back from the
    // page lands there again; -1 for none.
    property int systemSec: -1
    property int systemPick: -1
    // The group the menu opens on ("" for the top; the IPC's `menu setup`).
    property string menuGroup: ""
    // Opened by its own key (SUPER+V, SUPER+.): Clipboard or Emoji alone,
    // without the menu around it (ADR 0330); Esc closes it.
    property bool menuAlone: false
    onLauncherOpenChanged: { if (launcherOpen) closeRooms(); else { menuPage = ""; menuGroup = ""; installWords = ""; installBack = ""; menuFrom = ""; menuAlone = false; defaultsKind = ""; systemSec = -1; systemPick = -1; } }
    // The Themes room is one surface among the others (ADR 0251): any of
    // them opening, by key, IPC or click, closes it (and puts back what it
    // was trying).
    onBarModeChanged: if (barMode) closeRooms()
    onSwitcherChanged: if (switcher) closeRooms()
    onPageChanged: if (page !== "") closeRooms()
    // The rooms over the whole screen (the Themes room, ADR 0251; the
    // Fingerprint room, ADR 0325): any other surface opening closes them.
    function closeRooms() {
        root.themesOpen = false;
        root.fingerprintOpen = false;
        root.shelfOpen = false;
        root.shelfByKey = false;
        root.wallpapersOpen = false;
    }
    function launcher() {
        root.wallpapersOpen = false;
        root.themesOpen = false;
        root.page = "";
        root.switcher = false;
        root.menuAlone = false;
        root.launcherOpen = !root.launcherOpen;
    }
    // The Themes room (ADR 0251): SUPER+SHIFT+T, the menu's Themes or the
    // theme tile. One surface at a time: the menu and a panel close.
    property bool themesOpen: false
    function themes() {
        root.fingerprintOpen = false;
        root.closeShelf();
        root.page = "";
        root.switcher = false;
        root.barMode = false;
        root.wallpapersOpen = false;
        root.launcherOpen = false;
        root.themesOpen = !root.themesOpen;
    }
    // The wallpaper changer (ADR 0405): SUPER+CTRL+Space or the menu's
    // Wallpapers, the Themes room's row of cards for pictures. One room
    // at a time, like the Themes room.
    property bool wallpapersOpen: false
    // The picture being tried there, shown on the desktop over the one
    // kept; "" when none is.
    property string wallpaperTried: ""
    // Closed any way at all, the picture in use comes back: the changer's
    // window is let go as it closes (ADR 0410), so it cannot say so.
    onWallpapersOpenChanged: {
        if (!root.wallpapersOpen)
            root.wallpaperTried = "";
    }
    // Whether `screen` is the one in use (the focused monitor; any
    // screen while none is known), as the rooms read it.
    function onScreen(screen) {
        const m = Hyprland.focusedMonitor;
        return !m || !screen || m.name === screen.name;
    }
    function wallpapers() {
        root.fingerprintOpen = false;
        root.closeShelf();
        root.page = "";
        root.switcher = false;
        root.barMode = false;
        root.launcherOpen = false;
        root.themesOpen = false;
        root.wallpapersOpen = !root.wallpapersOpen;
    }
    // The Fingerprint room (ADR 0325), from the menu's System group: one
    // surface at a time, like the Themes room.
    property bool fingerprintOpen: false
    function fingerprint(on) {
        if (on) {
            root.closeShelf();
            root.page = "";
            root.switcher = false;
            root.barMode = false;
            root.launcherOpen = false;
            root.themesOpen = false;
            root.wallpapersOpen = false;
        }
        root.fingerprintOpen = on;
    }
    function toggleSwitcher() {
        root.page = "";
        root.switcher = !root.switcher;
    }

    // ADR 0074: the steps of the desktop's start the shell has seen
    // (Handoff.js), each with when it was seen (ms since the epoch). The
    // desktop's cover (greeter/HandoffCover.qml) fills its line with them
    // and leaves once every one is seen. A step of every screen (the
    // wallpaper, the island, the rail) is seen when each screen has it.
    property var handoffSeen: ({})
    property var handoffAt: ({})
    property var handoffScreens: ({})
    function handoffStep(step) {
        if (root.handoffSeen[step])
            return;
        const seen = Object.assign({}, root.handoffSeen);
        const at = Object.assign({}, root.handoffAt);
        seen[step] = true;
        at[step] = Date.now();
        root.handoffAt = at;
        root.handoffSeen = seen;
    }
    function handoffScreen(step) {
        const n = Object.assign({}, root.handoffScreens);
        n[step] = (n[step] || 0) + 1;
        root.handoffScreens = n;
        if (n[step] >= Quickshell.screens.length)
            handoffStep(step);
    }
    // ADR 0333: the rest of the shell is made once the bar is on the
    // screen (the island and the rail on every screen) and the desktop's
    // cover, in a session greetd started, has gone, so nothing it costs
    // comes before the bar or falls in the cover's cross-fade; or after
    // restLimit with no cover up when the bar never says so. Latched:
    // never made twice, never taken back.
    readonly property int restLimit: 3000
    property bool restMade: false
    property bool coverUp: false
    readonly property bool barDrawn: root.handoffSeen.island === true && root.handoffSeen.rail === true
    readonly property bool restDue: root.barDrawn && !root.coverUp
    onRestDueChanged: if (root.restDue) Qt.callLater(root.makeRest)
    function makeRest() {
        if (root.restMade)
            return;
        root.restMade = true;
        if (Quickshell.env("SIMURVAN_PERF") === "1")
            console.info("simurvan-rest: made " + Date.now());
    }
    Timer {
        interval: root.restLimit
        running: !root.restMade && !root.coverUp
        onTriggered: root.makeRest()
    }
    // ADR 0074 (amended 2026-12-09): nothing lighter than the cover before
    // it. In a session greetd started (SIMURVAN_HANDOFF=1) the desktop is
    // held until the cover has drawn its first frame on every screen: the
    // wallpaper keeps its colour back, so what shows before the cover is
    // the compositor's night, never the theme's base (ISO E2E dual-boot run
    // 48300568058: the wallpaper's light came 0.6 s before the cover).
    // HandoffCover.qml lets go: at once when it shows no cover, per screen
    // as its window swaps its first frame, and when it leaves its first
    // phase (its limit, or the reveal).
    property bool desktopHeld: Quickshell.env("SIMURVAN_HANDOFF") === "1"
    // When the cover's first frame is on every screen, the desktop's first
    // frame, handoffAt.drawn is when (the speed line's first=,
    // HandoffCover.qml; not a step of the line).
    property var coverDrawnOn: ({})
    function coverDrawn(screenName) {
        if (!root.desktopHeld || root.coverDrawnOn[screenName])
            return;
        const n = Object.assign({}, root.coverDrawnOn);
        n[screenName] = true;
        root.coverDrawnOn = n;
        if (Object.keys(n).length >= Quickshell.screens.length) {
            root.handoffAt = Object.assign({}, root.handoffAt, { drawn: Date.now() });
            root.desktopHeld = false;
        }
    }
    function releaseDesktop() {
        root.desktopHeld = false;
    }
    // Log out (the power page): the cover comes back over the desktop, and
    // once it covers every screen, Hyprland exits leaving it on the screen
    // for the login screen (HandoffCover.qml).
    property bool leaving: false
    function logout() {
        root.page = "";
        root.switcher = false;
        root.leaving = true;
    }
}
