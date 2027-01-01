pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "MenuText.js" as MenuText

// The Simurvan menu's mind (ADR 0188): everything it can reach, one list,
// and a search over it. Apps come from Quickshell's own reading of the
// desktop entries (no process, nothing to wait for); every panel, every
// session action and the keys are in the same list, so one key (SUPER+Space)
// reaches all of it. What you open is remembered (how often, how lately)
// in ~/.local/state/simurvan/menu.json and comes first next time.
Singleton {
    id: root

    readonly property string stateFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/menu.json"

    // The shell's own entries come from actions.json (ADR 0196): every
    // action with a menu group. [id, title, words to match, icon, kind].
    readonly property var kindOf: ({ panel: "Panel", toggle: "Switch", tool: "Tool", shell: "Shell", power: "Session", menu: "Menu", sys: "System" })
    // An entry with `when` shows only where the machine can (ADR 0218):
    // Hibernate where logind says so, the firmware setup on UEFI.
    readonly property var places: Actions.menuActions.filter(a => System.can(a.when)).map(a => [a.id, a.title, a.words || "", a.icon || "", root.kindOf[a.id.slice(0, a.id.indexOf(":"))] || "Shell"])

    // The menu at rest (ADR 0195): its groups, from actions.json, each
    // opened with Enter or Right; typing searches everything at once.
    // [id, title, icon, words]
    readonly property var groups: Actions.groups.map(g => [g.id, g.title, g.icon, g.words])
    // The menu's tabs (ADR 0245), each holding some of the groups above:
    // [{ id, title, icon, groups }]. The tab a group lives in.
    readonly property var tabs: MenuText.tabs
    function tabOf(group) { return MenuText.tabOf(group); }
    function groupTitle(group) {
        const g = root.groups.find(x => x[0] === group);
        return g ? g[1] : "";
    }
    // A tab's rows: its groups' items, each group a section when it has
    // more than one.
    function tabRows(tab) { return MenuText.tabRows(tab, g => root.inGroup(g), g => root.groupTitle(g)); }
    // The group an item lives in.
    function groupOf(it) {
        if (it.id.startsWith("app:")) return "apps";
        const a = Actions.byId(it.id);
        return a && a.group ? a.group : "setup";
    }
    function groupItems() {
        return root.groups.map(g => ({ id: "group:" + g[0], title: g[1], words: g[3], icon: g[2], kind: "Group", entry: null }));
    }
    // A group's items: apps A to Z, the rest in the order above.
    function inGroup(group) {
        const out = root.items.filter(it => root.groupOf(it) === group);
        if (group === "apps") out.sort((a, b) => a.title.localeCompare(b.title));
        return out;
    }

    // Every item: { id, title, words, icon, kind, entry }.
    readonly property var items: {
        const out = places.map(p => ({ id: p[0], title: p[1], words: p[2], icon: p[3], kind: p[4], entry: null }));
        const apps = DesktopEntries.applications.values;
        for (let i = 0; i < apps.length; i++) {
            const a = apps[i];
            if (a.noDisplay) continue;
            out.push({
                id: "app:" + a.id,
                title: a.name,
                words: [a.genericName, a.comment, (a.keywords || []).join(" "), (a.categories || []).join(" ")].join(" ").toLowerCase(),
                icon: a.icon,
                kind: "App",
                entry: a
            });
        }
        return out;
    }

    // { id: [count, last-used seconds] }
    property var used: ({})

    // The search index (ADR 0245): every item's title and words folded
    // once, when the list changes (a desktop entry added or removed, an
    // action), so a key only walks this list and never re-reads anything.
    readonly property var index: MenuText.indexed(root.items, root.keys.apps)

    // The search in every language (ADR 0303): `simurvan menu keys` writes
    // every app's names in every language, in Latin letters and as sounds,
    // and which Latin key types each letter of every keyboard layout. It
    // runs when the apps change (a moment after, once for a burst), never
    // on a key or on opening the menu; the menu reads the file it wrote.
    readonly property string keysFile: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/simurvan/menu-keys.json"
    property var keys: ({ v: 1, apps: ({}), layouts: ({}), latin: ({}) })
    // The user's own layouts, for Latin letters typed while one of them
    // was meant.
    // The user's own layouts as the keys file names them: a variant they
    // type with is its own table, `layout(variant)` (ADR 0303).
    readonly property var mine: Keyboard.layouts.map(l => l.variant ? l.layout + "(" + l.variant + ")" : l.layout)
    readonly property var lang: ({ layouts: root.keys.layouts, latin: root.keys.latin, mine: root.mine })
    // Why each item of the last search was found, when not as typed:
    // "latin", "sound" or "keys:<layout>" (MenuText.rank).
    property var why: ({})

    // The search, on every key: the best 40 for `query` (MenuText.rank,
    // tested and timed in tests/menu_perf_test.sh and, in every language,
    // tests/menu_search_test.sh).
    function search(query) {
        if (query.trim() === "") return [];
        const why = {};
        const found = MenuText.rank(root.index, query, root.used, Math.floor(Date.now() / 1000), 40, { layouts: root.lang.layouts, latin: root.lang.latin, mine: root.lang.mine, why: why });
        root.why = why;
        return found;
    }

    Connections {
        target: DesktopEntries.applications
        function onValuesChanged() { rekey.restart(); }
    }
    // Only the variants need tables of their own (every layout's default
    // one is always written), so only a change in them writes the file
    // again. Keyboard makes its list anew on every switch of the layout in
    // use, and a binding would say "changed" each time even with the same
    // text, so the text is compared here before anything runs.
    // Set only below, never bound: a binding would already hold the new
    // text when the handler compares it.
    property string variants: ""
    Connections {
        target: Keyboard
        function onLayoutsChanged() {
            const v = MenuText.variantsOf(Keyboard.layouts);
            if (v === root.variants)
                return;
            root.variants = v;
            rekey.restart();
        }
    }
    // A change that lands while a run is still writing is not lost: it is
    // run once more after it (MenuText.rekeyStep), so the file always ends
    // from the latest apps and variants.
    // Whether a run is going is read from the process itself, so a run
    // that never started (no binary) never blocks the next one.
    property bool rekeyAgain: false
    function rekeyOn(ev) {
        const r = MenuText.rekeyStep({ running: ev === "exited" || keyer.running, again: root.rekeyAgain }, ev);
        root.rekeyAgain = r.state.again;
        // Started on the next turn of the event loop, so a run asked for
        // from onExited starts after the process has fully stopped.
        if (r.start)
            Qt.callLater(() => keyer.running = true);
    }
    Timer {
        id: rekey
        interval: 1500
        onTriggered: root.rekeyOn("due")
    }
    Process {
        id: keyer
        command: ["simurvan", "menu", "keys", "--out", root.keysFile].concat(root.variants === "" ? [] : root.variants.split(",").reduce((a, v) => a.concat(["--variant", v]), []))
        onExited: code => {
            if (code === 0)
                keysView.reload();
            root.rekeyOn("exited");
        }
    }
    FileView {
        id: keysView
        path: root.keysFile
        printErrors: false
        onLoaded: {
            try {
                const o = JSON.parse(text());
                if (o && o.v === 1 && o.apps && o.layouts && o.latin) root.keys = o;
            } catch (e) {}
        }
    }

    function remember(id) {
        const u = Object.assign({}, root.used);
        const old = u[id] || [0, 0];
        u[id] = [Math.min(old[0] + 1, 1000), Math.floor(Date.now() / 1000)];
        root.used = u;
        store.setText(JSON.stringify(u));
    }

    // Open an item: an app on the current workspace, a panel, a session
    // action (asked once more on the power panel for the ones that end it).
    // An action of the menu by its id (System's tiles, ADR 0340).
    function openId(id) {
        open(items.find(it => it.id === id));
    }
    function open(it) {
        if (!it) return;
        remember(it.id);
        Ui.launcherOpen = false;
        const [kind, name] = [it.id.slice(0, it.id.indexOf(":")), it.id.slice(it.id.indexOf(":") + 1)];
        // A picker found by the search opens alone, as its key does (ADR 0342).
        if (kind === "menu") { Ui.menuAlone = MenuText.pickers.indexOf(name) >= 0; Ui.launcherOpen = true; Ui.menuPage = name; return; }
        // Every app starts through simurvan defaults launch: one that runs
        // in a terminal opens in the terminal chosen in Default apps (ADR
        // 0259), and each runs in a scope of its own under app.slice, where
        // systemd-oomd may stop it when memory runs short, never the
        // desktop (ADR 0393).
        if (kind === "app") Quickshell.execDetached(["simurvan", "defaults", "launch", it.entry.id]);
        else if (kind === "panel") Ui.open(name);
        else if (kind === "shell" && name === "projects") Ui.toggleSwitcher();
        else if (kind === "shell" && name === "focus") Focus.toggle();
        else if (kind === "shell" && name === "themes") Ui.themes();
        else if (kind === "shell" && name === "wallpapers") Ui.wallpapers();
        else if (kind === "shell" && name === "fingerprint") Fingerprint.open();
        else if (kind === "shell" && name === "barmode") Ui.toggleBarMode();
        else if (kind === "shell" && name === "shelf") Ui.openShelf(Ui.screenInUse(), true);
        else if (kind === "shell" && name === "bartop") Ui.setBarEdge("top");
        else if (kind === "shell" && name === "barbottom") Ui.setBarEdge("bottom");
        else if (kind === "shell" && name === "barleft") Ui.setBarEdge("left");
        else if (kind === "shell" && name === "barright") Ui.setBarEdge("right");
        else if (kind === "shell" && name === "barorder") Ui.resetBarOrder();
        else if (kind === "shell" && name === "barstrip") Ui.setBarStyle("strip");
        else if (kind === "shell" && name === "barfloat") Ui.setBarStyle("float");
        else if (kind === "shell" && name === "barisland") Ui.setBarStyle("island");
        else if (kind === "shell" && name === "barcapsule") Ui.setBarStyle("capsule");
        else if (kind === "shell" && name === "barbare") Ui.setBarStyle("bare");
        // ADR 0306: the power mode lives on the Battery panel.
        else if (kind === "shell" && name === "powermode") Ui.open("battery");
        else if (kind === "shell" && name === "earlier") { Ui.open("updates"); Updates.loadSnapshots(); }
        else if (kind === "sys") System.run(name);
        else if (kind === "toggle") {
            if (name === "dnd") Status.setDnd(!Status.dnd);
            else if (name === "night") Status.setNightLight(!Status.nightLight);
            else if (name === "awake") Toggles.toggleKeepAwake();
            else if (name === "mic") Toggles.toggleMic();
            // ADR 0371: Appearance's switches.
            else if (name === "glass" || name === "rounded") LiveSettings.flip(name);
        } else if (kind === "tool") {
            // After the menu has left the screen, or it is in the picture.
            later.tool = name;
            later.restart();
        }
        else if (kind === "power") {
            if (name === "lock") Quickshell.execDetached(["/usr/share/simurvan/bin/lock"]);
            else if (name === "suspend") Quickshell.execDetached(["/usr/share/simurvan/bin/lock", "--suspend"]);
            else if (name === "hibernate") Quickshell.execDetached(["/usr/share/simurvan/bin/lock", "--hibernate"]);
            // Log out, restart, the firmware setup, shut down: the power
            // panel opens with that button ready; Enter once more does it.
            else { Ui.powerAsk = name; Ui.open("power"); }
        }
    }

    Timer {
        id: later
        property string tool: ""
        interval: 220
        onTriggered: {
            if (tool === "screenshot") Toggles.screenshot(false);
            else if (tool === "screen") Toggles.screenshot(true);
            else if (tool === "record") Toggles.toggleRecord();
        }
    }

    Component.onCompleted: {
        Quickshell.execDetached(["mkdir", "-p", root.stateFile.replace(/\/[^\/]*$/, "")]);
        // Once at start: the apps or the layouts may have changed while the
        // shell was not running. What the last run wrote is read at once.
        rekey.restart();
    }

    FileView {
        id: store
        path: root.stateFile
        printErrors: false
        atomicWrites: true
        onLoaded: {
            try {
                const o = JSON.parse(text());
                root.used = (o && typeof o === "object" && !Array.isArray(o)) ? o : ({});
            } catch (e) {
                root.used = ({});
            }
        }
    }
}
