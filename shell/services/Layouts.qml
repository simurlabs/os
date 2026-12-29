pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "LayoutsLogic.js" as LayoutsLogic

// Window layouts (ADR 0370): Tile, Main, Scroll, Stack and Float, each
// workspace its own. Hyprland's config (hypr/layouts.lua) owns the
// switch's keys and Rust (`simurvan layouts`) owns the choice; this only
// shows them. The picks are read from the state file, watched, so nothing
// polls; the switch is heard from Hyprland's events
// ("custom>>simurvan-layouts open|lit|close"); the settings are the
// layouts section of Layers. A change goes through `simurvan layouts set`
// or `config`; a click on the switch asks the Lua module, which keeps the
// keys and the shell in step.
Singleton {
    id: root

    readonly property var names: ["tile", "main", "scroll", "stack", "float"]
    function title(n) {
        return ({ tile: "Tile", main: "Main", scroll: "Scroll", stack: "Stack", float: "Float" })[n] || "Tile";
    }
    function glyph(n) {
        return "layout-" + (root.names.indexOf(n) >= 0 ? n : "tile");
    }
    function known(n) {
        return root.names.indexOf(n) >= 0;
    }

    // Every workspace's pick: { "3": "scroll" }; a name not known is Tile.
    property var picks: ({})
    readonly property int focusedId: Hyprland.focusedWorkspace ? Hyprland.focusedWorkspace.id : 0
    readonly property string current: root.pickOf(root.focusedId)
    function pickOf(id) {
        const p = root.picks[String(id)];
        return p === undefined ? "tile" : (root.known(p) ? p : "tile");
    }

    // The settings layer (Layers.layouts): what a screen's new workspace
    // takes, and when the bar shows the glyph. A value not known is
    // ignored here as in Lua and Rust.
    readonly property var settings: Layers.layouts || ({})
    function screenLayout(shape) {
        const v = root.settings[shape];
        return v === undefined ? ({ wide: "scroll", tall: "main", other: "tile" })[shape] : (root.known(v) ? v : "tile");
    }
    readonly property string single: root.settings.single === "full" ? "full" : "centred"
    readonly property bool dialogs: root.settings.dialogs !== false
    readonly property string barShow: ["always", "changed", "never"].indexOf(root.settings.bar) >= 0 ? root.settings.bar : ""
    // A screen's shape, as hypr/layouts.lua says it.
    function shapeOf(mon) {
        if (!mon)
            return "other";
        let w = mon.width, h = mon.height;
        const t = mon.lastIpcObject ? mon.lastIpcObject.transform : 0;
        if (t % 2 === 1) {
            const x = w;
            w = h;
            h = x;
        }
        if (!(w > 0 && h > 0))
            return "other";
        return h > w ? "tall" : (w / h >= 2.1 ? "wide" : "other");
    }
    readonly property string focusedShape: root.shapeOf(Hyprland.focusedMonitor)
    // The bar's glyph: Always, Only when changed (the workspace is not on
    // its screen's layout), or Never. Missing (no system layer): shown.
    readonly property bool barShows: root.barShow === "never" ? false : root.barShow === "changed" ? root.current !== root.screenLayout(root.focusedShape) : true

    // The same for one screen's bar: its monitor and its workspace's layout.
    function showsOn(mon, layout) {
        if (root.barShow === "never")
            return false;
        if (root.barShow === "changed")
            return layout !== root.screenLayout(root.shapeOf(mon || Hyprland.focusedMonitor));
        return true;
    }

    // The bar glyph's Scroll dots and Stack count read the windows, and
    // only while a screen shows Scroll or Stack: Hyprland is asked again on
    // a window event (opened, closed, moved, focused, floated), never on a
    // clock.
    readonly property bool wantsWindows: root.barShow !== "never" && Hyprland.monitors.values.some(m => {
        const l = root.pickOf(m.activeWorkspace ? m.activeWorkspace.id : 0);
        return l === "scroll" || l === "stack";
    })
    onWantsWindowsChanged: if (root.wantsWindows) Qt.callLater(root.refreshWindows)
    readonly property var windows: root.wantsWindows ? Hyprland.toplevels.values.map(t => {
        const o = t.lastIpcObject || {};
        return { address: t.address, at: o.at, floating: !!o.floating, workspace: t.workspace ? t.workspace.id : (o.workspace ? o.workspace.id : 0) };
    }) : []
    readonly property string activeAddress: Hyprland.activeToplevel ? Hyprland.activeToplevel.address : ""
    function refreshWindows() {
        Hyprland.refreshToplevels();
    }
    readonly property var windowEvents: ["openwindow", "closewindow", "movewindowv2", "activewindowv2", "changefloatingmode", "workspacev2"]

    // The switch, as the Lua module says.
    property bool switching: false
    property string switchWs: ""
    property string switchCurrent: "tile"
    property string lit: "main"
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (root.wantsWindows && root.windowEvents.indexOf(event.name) >= 0)
                Qt.callLater(root.refreshWindows);
            if (event.name !== "custom")
                return;
            const parts = String(event.data).trim().split(/\s+/);
            if (parts[0] !== "simurvan-layouts")
                return;
            // A key moved the light: the keys have it (ADR 0346).
            if (parts[1] === "open" || parts[1] === "lit")
                Ui.keysShown = true;
            if (parts[1] === "open" && parts.length >= 5) {
                root.switchWs = parts[2];
                root.switchCurrent = root.known(parts[3]) ? parts[3] : "tile";
                root.lit = root.known(parts[4]) ? parts[4] : "tile";
                root.switching = true;
            } else if (parts[1] === "lit" && parts.length >= 3) {
                root.lit = root.known(parts[2]) ? parts[2] : root.lit;
            } else if (parts[1] === "close") {
                root.switching = false;
            }
        }
    }
    function choose(n) {
        if (root.known(n))
            Hyprland.dispatch("simurvan.layout.choose(\"" + n + "\")");
    }
    // The bar's glyph names its own screen's workspace.
    function openFromBar(id) {
        if (id > 0)
            Hyprland.dispatch("simurvan.layout.from_bar(\"" + id + "\")");
        else
            Hyprland.dispatch("simurvan.layout.from_bar()");
    }
    // The pointer lit a layout on the switch: Lua applies that one.
    function light(n) {
        if (root.known(n))
            Hyprland.dispatch("simurvan.layout.light(\"" + n + "\")");
    }
    function cancel() {
        Hyprland.dispatch("simurvan.layout.close()");
        root.switching = false;
    }

    // What went wrong with the last change, said once on the page.
    property string error: ""
    // A choice or setting made while one is being written waits and is
    // written next (the last choice, every setting key), never dropped.
    property string waitingSet: ""
    property var waitingConfig: ({})
    function set(n) {
        if (!root.known(n) || root.focusedId <= 0)
            return;
        root.error = "";
        const p = Object.assign({}, root.picks);
        p[String(root.focusedId)] = n;
        root.picks = p;
        const cmd = ["simurvan", "layouts", "set", "--workspace", String(root.focusedId), n];
        if (setter.running) {
            root.waitingSet = JSON.stringify(cmd);
            return;
        }
        setter.command = cmd;
        setter.running = true;
    }
    function config(key, value) {
        root.error = "";
        const w = Object.assign({}, root.waitingConfig);
        w[key] = String(value);
        root.waitingConfig = w;
        if (configer.running)
            return;
        root.configNext();
    }
    function configNext() {
        const keys = Object.keys(root.waitingConfig);
        if (keys.length === 0)
            return;
        const cmd = ["simurvan", "layouts", "config"];
        for (const k of keys)
            cmd.push("--" + k, root.waitingConfig[k]);
        root.waitingConfig = {};
        configer.command = cmd;
        configer.running = true;
    }

    readonly property string stateFile: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/layouts.json"
    FileView {
        id: state
        path: root.stateFile
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                const j = JSON.parse(text());
                root.picks = j && typeof j.workspaces === "object" && j.workspaces ? j.workspaces : {};
            } catch (e) {
                root.picks = {};
            }
        }
        onLoadFailed: root.picks = {}
    }
    Process {
        id: setter
        stderr: StdioCollector {
            id: setterErr
        }
        onExited: code => {
            if (code !== 0)
                root.error = setterErr.text.replace(/^error: /, "").trim() || "The layout did not change";
            if (root.waitingSet !== "") {
                setter.command = JSON.parse(root.waitingSet);
                root.waitingSet = "";
                setter.running = true;
            }
            state.reload();
        }
    }
    Process {
        id: configer
        stderr: StdioCollector {
            id: configErr
        }
        onExited: code => {
            if (code !== 0)
                root.error = configErr.text.replace(/^error: /, "").trim() || "The setting was not kept";
            root.configNext();
        }
    }
}
