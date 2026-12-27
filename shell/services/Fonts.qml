pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The system's fonts (ADR 0339): the ones that can write the whole
// interface, read by `simurvan font list --json` each time the Fonts room
// opens, never polled, so a font installed since shows by itself. The
// interface font is chosen here and kept by `simurvan font set`, which
// writes the one fontconfig file every program reads; the code font is
// not chosen here and Persian falls back to Vazirmatn.
Singleton {
    id: root

    property var fonts: []             // [{ family, fresh, fits }], by name
    property string sans: "Inter"      // the interface font in use
    property string mono: "" // the code font in use, as the backend says
    property bool loading: false
    // Why the list could not be read, and why a choice could not be kept:
    // apart, so a list read again clears its own and nothing else
    // (review on #401).
    property string listError: ""
    property string setError: ""
    readonly property string error: root.setError !== "" ? root.setError : root.listError
    // A choice made while another is being written: kept and written
    // next, so the latest choice is the one that stays (review on #401).
    property string pending: ""
    // Each choice counts here; a read started before the last choice
    // brings the fonts but never the choice back (review on #401).
    property int chosen: 0

    // The fonts in use at the start, from the room's file alone: the shell
    // writes in its font from the first frame, and the Fonts tile names it,
    // without listing every font or marking any as seen (review on #401).
    Component.onCompleted: {
        current.startedAt = root.chosen;
        current.running = true;
    }

    function load() {
        if (lister.running)
            return;
        root.loading = true;
        lister.startedAt = root.chosen;
        lister.running = true;
    }
    // The choice shows at once; the file is written after it, and a choice
    // that could not be kept goes back with the reason.
    function set(family) {
        if (family === root.sans)
            return;
        root.setError = "";
        root.chosen++;
        if (setter.running) {
            root.sans = family;
            root.pending = family;
            return;
        }
        setter.was = root.sans;
        root.sans = family;
        root.write(family);
    }
    // Writes one choice; the shell already shows it.
    function write(family) {
        setter.writing = family;
        setter.command = ["simurvan", "font", "set", "--interface", family];
        setter.running = true;
    }

    // What a read says the fonts in use are: taken only when no choice was
    // made since the read began.
    // The font in use always has its row: a list read before the latest
    // choice was written may not name it (review on #401).
    function keepInUse(list) {
        if (root.sans === "" || list.some(f => f.family === root.sans))
            return list;
        return list.concat([
            {
                family: root.sans,
                fresh: false,
                fits: false
            }
        ]).sort((a, b) => a.family.localeCompare(b.family));
    }
    function take(j, startedAt) {
        if (startedAt !== root.chosen || setter.running)
            return;
        root.sans = j.interface || root.sans;
        root.mono = j.mono || root.mono;
    }
    Process {
        id: current
        property int startedAt: 0
        command: ["simurvan", "font", "current", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.take(JSON.parse(text), current.startedAt);
                } catch (e) {}
            }
        }
    }
    Process {
        id: lister
        property int startedAt: 0
        command: ["simurvan", "font", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                root.loading = false;
                try {
                    const j = JSON.parse(text);
                    // The choice first: the list then opens on the font in
                    // use (review on #401).
                    root.take(j, lister.startedAt);
                    root.fonts = root.keepInUse(j.fonts || []);
                    root.listError = "";
                } catch (e) {
                    root.listError = "Could not read the installed fonts";
                }
            }
        }
    }
    Process {
        id: setter
        property string was: ""
        stderr: StdioCollector {
            id: setErr
        }
        property string writing: ""
        onExited: code => {
            const next = root.pending;
            root.pending = "";
            // A choice kept clears any earlier failure: the error always
            // speaks of the last write (review on #401).
            if (code === 0) {
                setter.was = setter.writing;
                root.setError = "";
            } else
                root.setError = setErr.text.replace(/^error: /, "").trim() || "Could not change the font";
            if (next !== "" && next !== setter.was)
                Qt.callLater(root.write, next);
            else if (code !== 0)
                root.sans = setter.was;
        }
    }
}
