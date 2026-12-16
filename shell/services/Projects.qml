pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

// Projects from system.toml (via `simurvan project list`) and the one in use.
// Each project lives on its own named Hyprland workspace, `p:<name>`.
Singleton {
    id: root

    property var list: []
    property string currentName: ""
    property string branch: ""
    property int changes: 0
    // A project just added (the New project panel): opened once the list
    // read again from system.toml has it.
    property string pending: ""

    readonly property var current: {
        for (const p of list) if (p.name === currentName) return p;
        return null;
    }
    readonly property string configFile: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan/system.toml"

    function workspaceName(p) { return "p:" + p.name; }

    function openProject(p) {
        if (!p) return;
        root.currentName = p.name;
        const ws = workspaceName(p);
        Hypr.focusWorkspace("name:" + ws);
        const hasWindows = Hyprland.workspaces.values.some(w => w.name === ws && w.toplevels.values.length > 0);
        // A project opens with a terminal in its folder the first time.
        if (!hasWindows)
            Hypr.execOn("name:" + ws, "foot --working-directory=" + Hypr.sh(p.path));
    }

    // Follow the focused workspace: landing on p:<name> makes it current.
    Connections {
        target: Hyprland
        function onFocusedWorkspaceChanged() {
            const w = Hyprland.focusedWorkspace;
            if (w && w.name.startsWith("p:")) root.currentName = w.name.slice(2);
        }
    }

    Process {
        id: load
        command: ["simurvan", "project", "list"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try { root.list = JSON.parse(text); } catch (e) { root.list = []; }
                if (root.currentName === "" && root.list.length > 0) root.currentName = root.list[0].name;
                if (root.pending !== "") {
                    const p = root.list.find(x => x.name === root.pending);
                    if (p) { root.pending = ""; root.openProject(p); }
                }
            }
        }
    }

    FileView {
        path: root.configFile
        watchChanges: true
        printErrors: false
        onFileChanged: load.running = true
    }

    // Branch and the number of changed files, for the island.
    // --no-optional-locks: a background status must never take the index
    // lock, or the user's own `git commit` can fail with "index.lock exists"
    // (git-status(1), "Background refresh"). A Process takes no shell, so a
    // path with spaces or quotes is passed as one argument.
    Process {
        id: git
        command: root.current ? ["git", "--no-optional-locks", "-C", root.current.path, "status", "--porcelain=v1", "--branch"] : ["true"]
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split("\n").filter(l => l.length > 0);
                const head = lines.length > 0 && lines[0].startsWith("## ") ? lines[0].slice(3) : "";
                root.branch = head.split("...")[0].replace(/^No commits yet on /, "");
                root.changes = Math.max(0, lines.length - 1);
            }
        }
        onExited: code => { if (code !== 0) { root.branch = ""; root.changes = 0; } }
    }
    // Every 5 s, and never two at once: on a large repository a status can
    // take longer than the interval.
    Timer {
        interval: 5000
        repeat: true
        running: root.current !== null
        triggeredOnStart: true
        onTriggered: if (!git.running) git.running = true
    }
}
