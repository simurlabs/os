pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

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

    // How well `q` matches `s`: 0 for no match. Whole-word starts and a
    // match at the very start count most; letters in order with gaps still
    // match (ff finds Firefox).
    function score(q, s) {
        if (q === "") return 1;
        s = s.toLowerCase();
        const at = s.indexOf(q);
        if (at === 0) return 100 - Math.min(s.length, 40) * 0.1;
        if (at > 0) return (/[\s\-_.]/.test(s[at - 1]) ? 80 : 55) - at * 0.2;
        let si = 0, run = 0, best = 0, gaps = 0;
        for (let qi = 0; qi < q.length; qi++) {
            const found = s.indexOf(q[qi], si);
            if (found < 0) return 0;
            if (found === si) { run++; best = Math.max(best, run); } else { run = 1; gaps += found - si; }
            si = found + 1;
        }
        return Math.max(1, 30 + best * 3 - gaps * 0.5);
    }
    function frecency(id) {
        const u = root.used[id];
        if (!u) return 0;
        const ageDays = Math.max(0, (Date.now() / 1000 - u[1]) / 86400);
        return u[0] * (ageDays < 1 ? 4 : ageDays < 7 ? 2 : ageDays < 30 ? 1 : 0.5);
    }
    function search(query) {
        const q = query.trim().toLowerCase();
        const scored = [];
        for (const it of root.items) {
            const t = score(q, it.title);
            const w = q === "" ? 0 : score(q, it.words) * 0.6;
            const s = Math.max(t, w);
            if (s <= 0) continue;
            scored.push([s + Math.min(20, frecency(it.id) * 2), it, s]);
        }
        // Letters scattered far apart do not crowd out real matches (ADR
        // 0217): once something matches well, a hit scoring under 45% of
        // the best is left out.
        if (q !== "") {
            const best = scored.reduce((m, x) => Math.max(m, x[2]), 0);
            for (let k = scored.length - 1; k >= 0; k--)
                if (scored[k][2] < best * 0.45) scored.splice(k, 1);
        }
        scored.sort((a, b) => b[0] - a[0] || a[1].title.localeCompare(b[1].title));
        if (q === "") {
            // Nothing typed: what you use, then the panels; apps A to Z.
            const recent = scored.filter(x => root.used[x[1].id]).slice(0, 6).map(x => x[1]);
            const rest = root.items.filter(it => recent.indexOf(it) < 0 && it.kind !== "Session")
                .sort((a, b) => (a.kind === "App") - (b.kind === "App") || a.title.localeCompare(b.title));
            return recent.concat(rest).slice(0, 60);
        }
        return scored.slice(0, 40).map(x => x[1]);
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
    function open(it) {
        if (!it) return;
        remember(it.id);
        Ui.launcherOpen = false;
        const [kind, name] = [it.id.slice(0, it.id.indexOf(":")), it.id.slice(it.id.indexOf(":") + 1)];
        if (kind === "menu") { Ui.launcherOpen = true; Ui.menuPage = name; return; }
        if (kind === "app") it.entry.execute();
        else if (kind === "panel") Ui.open(name);
        else if (kind === "shell" && name === "projects") Ui.toggleSwitcher();
        else if (kind === "shell" && name === "focus") Focus.toggle();
        else if (kind === "shell" && name === "barmode") Ui.toggleBarMode();
        else if (kind === "shell" && name === "bartop") Ui.setBarEdge("top");
        else if (kind === "shell" && name === "barbottom") Ui.setBarEdge("bottom");
        else if (kind === "shell" && name === "earlier") { Ui.open("updates"); Updates.loadSnapshots(); }
        else if (kind === "sys") System.run(name);
        else if (kind === "toggle") {
            if (name === "dnd") Status.setDnd(!Status.dnd);
            else if (name === "night") Status.setNightLight(!Status.nightLight);
            else if (name === "awake") Toggles.toggleKeepAwake();
            else if (name === "mic") Toggles.toggleMic();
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

    Component.onCompleted: Quickshell.execDetached(["mkdir", "-p", root.stateFile.replace(/\/[^\/]*$/, "")])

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
