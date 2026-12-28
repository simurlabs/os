pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The shell's sections (bar, panels) from the three layers (ADR 0028),
// in this order, a later one winning key by key:
//   system   /usr/share/simurvan/shell/settings/<section>.json   sealed
//   machine  /etc/simurvan/<section>.json                         installer, admin
//   user     ~/.config/simurvan/<section>.json                    the user's
// A missing file is skipped without a word; a file that is not JSON is
// reported once and skipped; keys starting with "//" are comments. Files
// are watched, so a saved change shows at once. The shell writes one
// thing of its own: a choice made on the bar or in the menu (the clock's
// format, ADR 0353), merged into the user's layer, every other key kept,
// written atomically, and never over a user file it could not read.
Singleton {
    id: root

    readonly property string systemDir: Quickshell.shellPath("settings")
    readonly property string machineDir: "/etc/simurvan"
    readonly property string userDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan"

    readonly property var bar: barSection.value
    readonly property var panels: panelsSection.value
    // The user's own layer of the bar section, as it is on disk.
    readonly property var barUser: barSection.user.data

    // A section's user layer replaced by `data` (the caller merges: see
    // ClockFormat.saved). False, and nothing written, when the user's file
    // is there but is not JSON: it is the user's, and a choice is never
    // worth losing what they wrote.
    function write(name, data) {
        const s = name === "bar" ? barSection : name === "panels" ? panelsSection : null;
        if (!s || !data || typeof data !== "object" || Array.isArray(data))
            return false;
        if (s.user.broken) {
            console.warn("simurvan:", s.user.path, "is not valid JSON; not writing over it");
            return false;
        }
        Quickshell.execDetached(["mkdir", "-p", root.userDir]);
        s.user.data = data;
        s.user.setText(JSON.stringify(data, null, 2) + "\n");
        return true;
    }

    // One layer's file: its parsed object, or {} when missing or broken.
    component LayerFile: FileView {
        property var data: ({})
        // There, but not a JSON object: never written over (write()).
        property bool broken: false
        watchChanges: true
        printErrors: false
        // A write replaces the file in one rename: a reader (this shell,
        // an editor) never sees half of it.
        atomicWrites: true
        onFileChanged: reload()
        onLoaded: {
            try {
                const o = JSON.parse(text());
                broken = !(o && typeof o === "object" && !Array.isArray(o));
                data = broken ? ({}) : o;
                if (broken)
                    console.warn("simurvan:", path, "is not a JSON object");
            } catch (e) {
                console.warn("simurvan:", path, "is not valid JSON:", e);
                broken = true;
                data = ({});
            }
        }
        onLoadFailed: {
            broken = false;
            data = ({});
        }
    }

    // One section: system, machine, user, merged in that order.
    component Section: QtObject {
        id: section
        required property string name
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
}
