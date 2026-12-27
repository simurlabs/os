pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "EmojiLogic.js" as Logic

// The emoji (ADR 0330). Read once, the first time the Emoji tab opens, from
// `simurvan emoji index`: every emoji the system's font draws, in Unicode's
// groups, with its English name, its skin tones, and the words for it in
// English and in the languages of your keyboard layouts, all from the
// system's Unicode and CLDR data. Searched here, as you type.
//
// Enter types the emoji into the window in front (wtype, after the menu
// let go of the keyboard), never through the clipboard, so what you copied
// stays; Shift+Enter copies it. The skin tone and what you used lately are
// kept in ~/.local/state/simurvan/emoji.json.
Singleton {
    id: root

    readonly property string file: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/emoji.json"

    property var items: []
    property var groups: []
    // Read, and what it was read from: "" until then, "missing" without the
    // unicode-emoji package.
    property string status: ""
    property var recent: []
    property int tone: 0

    // Read the first time it is wanted; again when the layouts change.
    // Each read is for the layouts it was started with (readFor); one that
    // ends after they changed is left unused, and read again (review on #389).
    property bool wanted: false
    property string readFor: ""
    property bool again: false
    function ensure() {
        root.wanted = true;
        if (root.status === "" && !reader.running)
            root.read();
    }
    function read() {
        root.readFor = Logic.layoutKey(Keyboard.layouts);
        reader.command = ["simurvan", "emoji", "index"].concat(Logic.layoutArgs(Keyboard.layouts));
        reader.running = true;
    }
    Connections {
        target: Keyboard
        function onLayoutsChanged() {
            const act = Logic.onLayouts(root.readFor, Logic.layoutKey(Keyboard.layouts), reader.running, root.wanted);
            if (act === "after")
                root.again = true;
            else if (act === "now")
                root.read();
        }
    }
    Process {
        id: reader
        command: ["simurvan", "emoji", "index"]
        onExited: {
            if (!root.again)
                return;
            root.again = false;
            if (root.readFor !== Logic.layoutKey(Keyboard.layouts))
                root.read();
        }
        stdout: StdioCollector {
            onStreamFinished: {
                // Read for layouts no longer chosen: the read after it counts.
                if (root.readFor !== Logic.layoutKey(Keyboard.layouts))
                    return;
                let v = null;
                try {
                    v = JSON.parse(text);
                } catch (e) {
                    v = null;
                }
                if (v && v.missing) {
                    root.status = "missing";
                    return;
                }
                if (!v || !Array.isArray(v.emoji))
                    return;
                root.groups = v.groups || [];
                root.items = Logic.prepare(v);
                root.status = "ready";
            }
        }
    }

    // ---- Typed or copied.
    function type(it) {
        if (!it)
            return;
        typer.text = Logic.shown(it, root.tone);
        root.use(it);
        Ui.launcherOpen = false;
        typer.restart();
    }
    // A mark from Symbols (ADR 0342): typed or copied as it is, never kept
    // among the emoji used lately.
    function typeText(t) {
        if (!t)
            return;
        typer.text = t;
        Ui.launcherOpen = false;
        typer.restart();
    }
    function copyText(t) {
        if (t)
            Clipboard.copy({
                type: "text",
                text: t
            });
    }
    function copy(it) {
        if (!it)
            return;
        Clipboard.copy({
            type: "text",
            text: Logic.shown(it, root.tone)
        });
        root.use(it);
    }
    function use(it) {
        root.change({
            use: it.e
        });
    }
    function setTone(t) {
        root.change({
            tone: t
        });
    }
    // Before the file is read, a change is shown and kept aside, then made
    // again on top of what the file kept: never lost to the read, nor the
    // file written over before it was read (review on #389).
    property bool restored: false
    property var queued: []
    function change(c) {
        const s = Logic.change({
            recent: root.recent,
            tone: root.tone
        }, c);
        root.recent = s.recent;
        root.tone = s.tone;
        if (root.restored)
            root.save();
        else
            root.queued = root.queued.concat([c]);
    }
    // The file read (or none yet, the first time): what it kept, with what
    // changed before.
    function restore(text) {
        if (root.restored)
            return;
        const s = Logic.replay(Logic.fromFile(text), root.queued);
        const changed = root.queued.length > 0;
        root.queued = [];
        root.recent = s.recent;
        root.tone = s.tone;
        root.restored = true;
        if (changed)
            root.save();
    }
    // The menu lets go of the keyboard first, then the window in front gets
    // the emoji, as an argument (an emoji is no secret).
    Timer {
        id: typer
        property string text: ""
        interval: 180
        onTriggered: Quickshell.execDetached(["wtype", "--", typer.text])
    }

    // ---- Kept on disk.
    function save() {
        saver.restart();
    }
    Timer {
        id: saver
        interval: 300
        onTriggered: store.setText(Logic.toFile(root.recent, root.tone) + "\n")
    }
    Component.onCompleted: Quickshell.execDetached(["mkdir", "-p", root.file.slice(0, root.file.lastIndexOf("/"))])
    FileView {
        id: store
        path: root.file
        printErrors: false
        atomicWrites: true
        onLoaded: root.restore(text())
        onLoadFailed: root.restore("")
    }
}
