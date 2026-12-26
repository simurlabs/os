pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import "ClipboardLogic.js" as Logic

// The clipboard's history (ADR 0329). Two `wl-paste --watch` run from the
// shell's start, one for words and one for pictures; each copy goes
// through `simurvan clip capture`, which says what it is (a link, a
// colour, a key...) and keeps a picture under its own hash. The history
// lives here, newest first, and in ~/.local/state/simurvan/clipboard/
// history.json, readable by its owner only.
//
// What is never kept: a copy its program marks as sensitive (a password
// manager), and while the history is paused. A copy that looks like a key
// or a token is shown masked, is never written to the file and forgets
// itself after a minute. Two hundred are kept, pins aside; nine can be
// pinned, each pasted with Alt and its number from the menu.
//
// Paste puts the entry back on the clipboard, closes the menu, and presses
// the paste keys in the window that was in front: Ctrl+Shift+V in a
// terminal, Ctrl+V everywhere else. Copy only puts it back.
Singleton {
    id: root

    readonly property string dir: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/clipboard"
    readonly property string file: root.dir + "/history.json"

    property var entries: []
    property bool paused: false
    property bool loaded: false
    // Both watchers are running.
    readonly property bool ready: textWatch.running && imageWatch.running
    // Now, to the second while a secret counts down; else to the minute.
    property real now: Date.now()
    readonly property var pins: Logic.pins(root.entries)
    readonly property string kept: Logic.kept(root.entries.filter(e => e.kind !== "secret").length, root.paused)
    property int nextId: 1

    function rows(query) {
        return Logic.rows(Logic.search(root.entries, query), root.now);
    }

    // ---- What a copy turns into.
    function take(line) {
        let v;
        try {
            v = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (root.paused || !root.loaded)
            return;
        const t = ToplevelManager.activeToplevel;
        const app = t ? DesktopEntries.heuristicLookup(t.appId) : null;
        const from = app ? app.name : (t ? t.appId : "");
        const e = Logic.fromCapture(v, Date.now(), from, root.nextId++);
        if (!e)
            return;
        const r = Logic.add(root.entries, e);
        root.entries = r.list;
        if (r.dropped.some(x => x.type === "image"))
            root.sweepAfter = true;
        if (e.kind === "secret")
            ticker.restart();
        root.save();
    }

    function remove(id) {
        const e = root.entries.find(x => x.id === id);
        root.entries = Logic.remove(root.entries, id);
        if (e && e.type === "image")
            root.sweepAfter = true;
        root.save();
    }
    function clear() {
        root.entries = Logic.clear(root.entries);
        root.sweepAfter = true;
        root.save();
    }
    // False when a tenth pin is refused.
    function togglePin(id) {
        const next = Logic.togglePin(root.entries, id, Date.now());
        if (next === null)
            return false;
        root.entries = next;
        root.save();
        return true;
    }
    // Paused, the watchers stop: nothing is read, and no picture is
    // written, until Resume (Greptile on #388).
    function setPaused(on) {
        root.paused = on;
        root.watch();
        root.save();
    }
    function watch() {
        textWatch.running = !root.paused;
        imageWatch.running = !root.paused;
    }

    // ---- Back on the clipboard, and pasted.
    // Back on the clipboard: a picture from its file, files as a
    // text/uri-list (so a file manager pastes the files), words as plain
    // text, always through standard input, never an argument.
    function copy(e) {
        if (!e)
            return;
        root.pasteAfter = false;
        root.put(e);
    }
    function put(e) {
        if (e.type === "image") {
            imagePutter.command = ["sh", "-c", "exec wl-copy --type \"$1\" < \"$2\"", "sh", e.mime, e.path];
            imagePutter.running = false;
            imagePutter.running = true;
            return;
        }
        putter.mime = e.kind === "file" ? "text/uri-list" : "text/plain;charset=utf-8";
        putter.text = e.text;
        putter.running = false;
        putter.running = true;
    }
    function paste(e) {
        if (!e)
            return;
        const t = ToplevelManager.activeToplevel;
        root.pasteKeys = t && root.terminals.indexOf(String(t.appId).toLowerCase()) >= 0 ? "CTRL SHIFT" : "CTRL";
        Ui.launcherOpen = false;
        // The keys are pressed only once wl-copy has set the clipboard (it
        // leaves its first process then), and a moment after the menu let
        // go of the keyboard: never the clipboard before (Greptile on #388).
        root.pasteAfter = true;
        root.put(e);
    }
    property bool pasteAfter: false
    function copied(code) {
        if (root.pasteAfter && code === 0)
            presser.restart();
        root.pasteAfter = false;
    }
    // The terminals that paste with Ctrl+Shift+V.
    readonly property var terminals: ["foot", "footclient", "kitty", "alacritty", "org.wezfurlong.wezterm", "com.mitchellh.ghostty", "xterm", "org.gnome.console", "org.gnome.ptyxis", "konsole"]
    property string pasteKeys: "CTRL"
    Timer {
        id: presser
        interval: 180
        onTriggered: Hyprland.dispatch("hl.dsp.send_shortcut({ mods = \"" + root.pasteKeys + "\", key = \"V\" })")
    }
    Process {
        id: putter
        property string text: ""
        property string mime: "text/plain;charset=utf-8"
        command: ["wl-copy", "--type", putter.mime]
        stdinEnabled: true
        onStarted: {
            putter.write(putter.text);
            // Not kept here once written: a key copied back must not outlive
            // its minute in this property (Greptile on #388).
            putter.text = "";
            putter.stdinEnabled = false;
        }
        onExited: code => {
            putter.stdinEnabled = true;
            root.copied(code);
        }
    }
    Process {
        id: imagePutter
        onExited: code => root.copied(code)
    }

    // Opened with the app for it: a link in the browser, a picture or a
    // file with its app, an address in mail.
    function canOpen(e) {
        return !!e && (e.type === "image" || e.kind === "link" || e.kind === "email" || e.kind === "file");
    }
    function open(e) {
        if (!root.canOpen(e))
            return;
        let target = "";
        if (e.type === "image")
            target = e.path;
        else if (e.kind === "link")
            target = /^https?:\/\//i.test(e.text.trim()) ? e.text.trim() : "https://" + e.text.trim();
        else if (e.kind === "email")
            target = "mailto:" + e.text.trim();
        else
            target = e.text.split(/\r?\n/).map(l => l.trim()).find(l => l.startsWith("file://")) || "";
        if (target === "")
            return;
        Ui.launcherOpen = false;
        Quickshell.execDetached(["xdg-open", target]);
    }

    // ---- Kept on disk, a moment after the last change.
    property bool sweepAfter: false
    function save() {
        saver.restart();
    }
    Timer {
        id: saver
        interval: 300
        onTriggered: store.setText(Logic.toFile(root.entries, root.paused) + "\n")
    }
    Process {
        id: sweeper
        command: ["simurvan", "clip", "sweep", root.file]
    }
    Timer {
        id: lateSweep
        interval: 61000
        onTriggered: sweeper.running = true
    }
    FileView {
        id: store
        path: root.file
        printErrors: false
        atomicWrites: true
        onLoaded: {
            const r = Logic.fromFile(text());
            root.entries = r.list;
            root.paused = r.paused;
            root.nextId = r.list.reduce((m, e) => Math.max(m, Number(e.id) || 0), 0) + 1;
            root.loaded = true;
            root.watch();
        }
        onLoadFailed: {
            root.loaded = true;
            root.watch();
        }
        onSaved: if (root.sweepAfter) {
            root.sweepAfter = false;
            sweeper.running = true;
            // A picture forgotten within its first minute is younger than
            // the sweep takes; once more after the minute (Greptile on #388).
            lateSweep.restart();
        }
    }

    // Secrets count down and go; the ages move on.
    Timer {
        id: ticker
        interval: root.entries.some(e => e.kind === "secret") ? 1000 : 30000
        running: true
        repeat: true
        onTriggered: {
            root.now = Date.now();
            const left = Logic.expire(root.entries, root.now);
            if (left.length !== root.entries.length)
                root.entries = left;
        }
    }

    // ---- The two watchers, started again a moment after either stops
    // (3 s, doubling to 5 minutes while they fail at once).
    Process {
        id: textWatch
        command: ["wl-paste", "--type", "text", "--watch", "simurvan", "clip", "capture", "text"]
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: if (!root.paused)
            again.start()
    }
    Process {
        id: imageWatch
        command: ["wl-paste", "--type", "image", "--watch", "simurvan", "clip", "capture", "image"]
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: if (!root.paused)
            again.start()
    }
    property int wait: 3000
    Timer {
        id: again
        interval: root.wait
        onTriggered: {
            root.watch();
            root.wait = Math.min(root.wait * 2, 300000);
        }
    }
    Timer {
        // Running for a minute: the next stop waits 3 s again.
        interval: 60000
        running: root.ready
        onTriggered: root.wait = 3000
    }
    Component.onCompleted: {
        // The watchers start once the history is read, paused or not.
        Quickshell.execDetached(["sh", "-c", "mkdir -p \"$1\" && chmod 700 \"$1\"", "sh", root.dir]);
    }
}
