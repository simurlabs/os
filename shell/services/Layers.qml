pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "LayerWrite.js" as LayerWrite

// The shell's sections (bar, panels) from the three layers (ADR 0028),
// in this order, a later one winning key by key:
//   system   /usr/share/simurvan/shell/settings/<section>.json   sealed
//   machine  /etc/simurvan/<section>.json                         installer, admin
//   user     ~/.config/simurvan/<section>.json                    the user's
// A missing file is skipped without a word; a file that is not JSON is
// reported once and skipped; keys starting with "//" are comments. Files
// are watched, so a saved change shows at once. The shell writes one
// thing of its own: a choice made on the bar or in the menu (the clock's
// format, ADR 0353), merged into the user's layer once that file was
// read, every other key kept, written atomically, and never over a user
// file it could not read (LayerWrite.js).
Singleton {
    id: root

    readonly property string systemDir: Quickshell.shellPath("settings")
    readonly property string machineDir: "/etc/simurvan"
    readonly property string userDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan"

    readonly property var bar: barSection.value
    readonly property var panels: panelsSection.value
    // The moving wallpaper's two settings (ADR 0355): motion, reduce_on_battery.
    readonly property var wallpaper: wallpaperSection.value
    // Window layouts (ADR 0370): the screens' layouts, one window on a
    // wide screen, the dialogs and the bar's glyph. Written only by
    // `simurvan layouts config`, never by the shell.
    readonly property var layouts: layoutsSection.value
    // A waiting write was refused (the user's file is broken or unreadable).
    signal refused(string name)
    // The user's own layer of the bar section, as it is on disk.
    readonly property var barUser: barSection.user.data

    // A section's user layer changed: `merge` takes the layer as read and
    // gives the whole new layer (ClockFormat.saved keeps every other key).
    // It runs only once the file's first read has ended, so nothing the
    // user wrote is lost to a click made at startup; it never runs over a
    // file that is there but broken or unreadable. False when refused.
    function write(name, merge) {
        const s = name === "bar" ? barSection : name === "panels" ? panelsSection : null;
        if (!s || typeof merge !== "function")
            return false;
        // Writes made while the first read waits are kept in order, one on
        // top of the other: a bar style and a clock format chosen at
        // startup are both kept (review on #462); the same key set twice
        // keeps the last.
        const first = s.pending;
        s.pending = first ? (u => {
            const a = first(u);
            return merge(a && typeof a === "object" && !Array.isArray(a) ? a : u);
        }) : merge;
        return root.flush();
    }
    // Every waiting write whose file has now been read.
    function flush() {
        let ok = true;
        for (const s of [barSection, panelsSection]) {
            if (!s.pending)
                continue;
            const what = LayerWrite.decide(s.user.readState);
            if (what === "wait")
                continue;
            if (what === "refuse") {
                console.warn("simurvan:", s.user.path, "is there but could not be read as JSON; not writing over it");
                s.pending = null;
                ok = false;
                root.refused(s.name);
                continue;
            }
            const data = s.pending(s.user.data);
            s.pending = null;
            if (!data || typeof data !== "object" || Array.isArray(data)) {
                ok = false;
                continue;
            }
            // Shown at once; FileView makes the folder if it is not there.
            s.user.data = data;
            s.user.setText(JSON.stringify(data, null, 2) + "\n");
        }
        return ok;
    }

    // One layer's file: its parsed object, or {} when missing or broken.
    component LayerFile: FileView {
        property var data: ({})
        // LayerWrite.js: loading, ready, missing, broken or unreadable.
        property string readState: "loading"
        watchChanges: true
        printErrors: false
        // A write replaces the file in one rename: a reader (this shell,
        // an editor) never sees half of it.
        atomicWrites: true
        onFileChanged: reload()
        onLoaded: {
            const r = LayerWrite.parse(text());
            if (r.state === "broken")
                console.warn("simurvan:", path, "is not a JSON object");
            data = r.data;
            readState = r.state;
            root.flush();
        }
        onLoadFailed: error => {
            data = ({});
            readState = LayerWrite.afterFail(error, FileViewError.FileNotFound);
            root.flush();
        }
        onSaveFailed: error => console.warn("simurvan: could not save", path + ":", FileViewError.toString(error))
    }

    // One section: system, machine, user, merged in that order.
    component Section: QtObject {
        id: section
        required property string name
        // A write waiting for the user file's first read (write()).
        property var pending: null
        readonly property var value: {
            const out = {};
            for (const layer of [system.data, machine.data, user.data])
                for (const k in layer)
                    if (!k.startsWith("//"))
                        out[k] = layer[k];
            return out;
        }
        property LayerFile system: LayerFile { path: root.systemDir + "/" + section.name + ".json" }
        property LayerFile machine: LayerFile { path: root.machineDir + "/" + section.name + ".json" }
        property LayerFile user: LayerFile { path: root.userDir + "/" + section.name + ".json" }
    }

    Section { id: barSection; name: "bar" }
    Section { id: panelsSection; name: "panels" }
    Section { id: wallpaperSection; name: "wallpaper" }
    Section { id: layoutsSection; name: "layouts" }
}
