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
    function ensure() {
        if (root.status === "" && !reader.running)
            reader.running = true;
    }
    Connections {
        target: Keyboard
        function onLayoutsChanged() {
            if (root.status !== "")
                root.status = "";
        }
    }
    Process {
        id: reader
        command: ["simurvan", "emoji", "index"].concat((Keyboard.layouts || []).reduce((a, l) => l && l.layout ? a.concat(["--layout", l.layout]) : a, []))
        stdout: StdioCollector {
            onStreamFinished: {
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
        root.recent = Logic.used(root.recent, it.e);
        root.save();
    }
    function setTone(t) {
        root.tone = t;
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
        onLoaded: {
            const r = Logic.fromFile(text());
            root.recent = r.recent;
            root.tone = r.tone;
        }
    }
}
