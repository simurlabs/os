pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import "KeysLogic.js" as KeysLogic
import "MenuText.js" as MenuText

// Every action of the desktop, once (ADR 0196): /usr/share/simurvan/
// actions.json. The Simurvan menu (its groups and entries), the Keys panel,
// the key chips on the bar and in each panel's header read it here, and
// Hyprland binds its keys from the same file (hypr/keys.lua), so a key
// shown is the key bound and every action is reached from the keyboard.
// Read once, at start, before anything is drawn.
Singleton {
    id: root

    // The installed shell (/usr/share/simurvan/shell) reads the installed
    // list; a checkout (previews, tests) reads the one beside its tree.
    readonly property string file: Quickshell.shellDir.startsWith("/usr/share/simurvan/")
        ? "/usr/share/simurvan/actions.json"
        : Quickshell.shellDir + "/../system/usr/share/simurvan/actions.json"

    property var data: ({ groups: [], key_groups: [], actions: [] })
    readonly property var all: data.actions || []
    readonly property var groups: data.groups || []
    readonly property var keyGroups: data.key_groups || []

    // The menu's entries: actions with a menu group.
    readonly property var menuActions: all.filter(a => a.group)
    // The keys a panel shows in its header: "wifi" -> ["SUPER", "CTRL", "W"].
    readonly property var panelKeys: {
        const out = {};
        for (const a of all) if (a.key && a.id.startsWith("panel:")) out[a.id.slice(6)] = a.key;
        return out;
    }
    // The Keys panel: [{ title, keys: [[chord, title], ...] }], in file order.
    readonly property var keySheet: keyGroups.map(g => ({
        title: g.title,
        keys: all.filter(a => a.keys === g.id && a.key).map(a => [a.key, a.title])
    }))

    // The Keys panel's sheet: every key of actions.json, then the keys
    // inside the menu, from the menu's own list, as one more group (ADR
    // 0255): { actions, keyGroups }.
    readonly property var keysPanel: KeysLogic.sheet(data, MenuText.keys)

    // The keys the Keys panel opens on (top_keys, ADR 0229), most used first.
    readonly property var topKeys: KeysLogic.top(all, data.top_keys || [])

    function byId(id) { return all.find(a => a.id === id) || null; }

    // Run an action as its key does (ADR 0229, the Keys panel's Enter),
    // once the panel has gone: a shell call through the shell's IPC, as
    // keys.lua runs it; anything else is the very dispatcher keys.lua bound
    // the key to, asked of Hyprland by id (simurvan.action). False for
    // what is not one key (SUPER and an arrow): nothing is run.
    function run(a) {
        const p = KeysLogic.plan(a);
        if (!p) return false;
        Ui.close();
        if (p.kind === "close") return true;
        later.plan = p;
        later.interval = Math.max(1, KeysLogic.delay(a));
        later.restart();
        return true;
    }
    Timer {
        id: later
        property var plan: null
        onTriggered: {
            if (!plan) return;
            if (plan.kind === "ipc") Quickshell.execDetached(["qs", "-p", Quickshell.shellDir, "ipc", "call", "shell"].concat(plan.args));
            else Hyprland.dispatch(plan.expr);
            plan = null;
        }
    }

    FileView {
        path: root.file
        blockLoading: true
        onLoaded: {
            try { root.data = JSON.parse(text()); } catch (e) { console.warn("actions.json: " + e); }
        }
    }
}
