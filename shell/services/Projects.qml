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

    readonly property var current: {
        for (const p of list) if (p.name === currentName) return p;
        return null;
    }
    readonly property string configFile: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan/system.toml"

    function workspaceName(p) { return "p:" + p.name; }

    // A project opens on its own workspace; the New project panel opens one
    // it has just added at once (ADR 0230), before the list is read again.
    function openProject(p) {
        if (!p) return;
        root.currentName = p.name;
        const ws = workspaceName(p);
        Hypr.focusWorkspace("name:" + ws);
        const hasWindows = Hyprland.workspaces.values.some(w => w.name === ws && w.toplevels.values.length > 0);
        // A project opens with a terminal in its folder the first time:
        // the terminal chosen in Default apps (ADR 0259).
        if (!hasWindows)
            Hypr.execOn("name:" + ws, "simurvan defaults open terminal --dir " + Hypr.sh(p.path));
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
    // (git-status(1), "Background refresh"). It also never writes the index,
    // so the read below never wakes the watch on the index (ADR 0332). A
    // Process takes no shell, so a path with spaces or quotes is passed as
    // one argument.
    Process {
        id: git
        stdout: StdioCollector {
            onStreamFinished: {
                const lines = text.split("\n").filter(l => l.length > 0);
                const head = lines.length > 0 && lines[0].startsWith("## ") ? lines[0].slice(3) : "";
                root.branch = head.split("...")[0].replace(/^No commits yet on /, "");
                root.changes = Math.max(0, lines.length - 1);
            }
        }
        onExited: code => {
            if (code !== 0) {
                root.branch = "";
                root.changes = 0;
            }
            if (root.gitAgain) {
                root.gitAgain = false;
                root.refreshGit();
            }
        }
    }
    // Read when something happened, never on a clock (ADR 0332): the
    // project changed, git itself wrote HEAD or the index (a commit, a
    // checkout, a stage), or the person did something on the desktop (a
    // window focused, a title changed as an editor saved, a workspace
    // changed), which is when files edited in place are worth counting
    // again. Left alone, nothing runs. Never two at once: on a large
    // repository a status can take longer than the next event.
    property bool gitAgain: false
    function refreshGit() {
        if (root.current === null)
            return;
        if (git.running) {
            root.gitAgain = true;
        } else {
            // Set at the start, never bound (see gitDirProc).
            git.command = ["git", "--no-optional-locks", "-C", root.current.path, "status", "--porcelain=v1", "--branch"];
            git.running = true;
        }
    }
    // Where git keeps HEAD and the index: `.git` in a plain repository,
    // elsewhere for a linked worktree or a submodule (its `.git` is a file
    // naming the place). Asked of git once per project, never guessed.
    property string gitDir: ""
    onCurrentChanged: {
        root.gitDir = "";
        findGitDir();
        refreshGit();
    }
    property bool gitDirAgain: false
    property string gitDirAsked: ""
    function findGitDir() {
        if (root.current === null)
            return;
        if (gitDirProc.running) {
            root.gitDirAgain = true;
            return;
        }
        // Set here, not bound: a binding may not have caught up with the
        // new project when the handler that asks runs.
        root.gitDirAsked = root.current.path;
        gitDirProc.command = ["git", "-C", root.current.path, "rev-parse", "--absolute-git-dir"];
        gitDirProc.running = true;
    }
    Process {
        id: gitDirProc
        onExited: if (root.gitDirAgain) {
            root.gitDirAgain = false;
            root.findGitDir();
        }
        stdout: StdioCollector {
            onStreamFinished: {
                const dir = text.trim();
                // An answer for the project before this one is dropped.
                if (root.current === null || root.current.path !== root.gitDirAsked)
                    return;
                if (dir !== root.gitDir) {
                    root.gitDir = dir;
                    if (dir !== "")
                        root.refreshGit();
                }
            }
        }
    }
    // A project that is not a repository yet: its folder is watched for
    // `.git` to appear (a `git init`, a clone into it), and git is asked
    // again where it keeps HEAD and the index.
    FileView {
        path: root.current && root.gitDir === "" ? root.current.path + "/.git" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: root.findGitDir()
    }
    FileView {
        path: root.gitDir !== "" ? root.gitDir + "/HEAD" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: settle.restart()
    }
    FileView {
        path: root.gitDir !== "" ? root.gitDir + "/index" : ""
        watchChanges: true
        printErrors: false
        onFileChanged: settle.restart()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (["activewindowv2", "windowtitlev2", "workspacev2"].indexOf(event.name) >= 0)
                settle.restart();
        }
    }
    // A burst of events (typing in a terminal retitles it) is one read.
    Timer {
        id: settle
        interval: 400
        onTriggered: root.refreshGit()
    }
}
