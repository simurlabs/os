pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "DefaultsList.js" as DefaultsList

// Default apps (ADR 0259): each kind of thing (web browser, terminal, text
// editor, files, mail, documents, images, video, music, archives), the app
// that opens it now and the installed apps that can, as `simurvan defaults
// list --json` reads them from the desktop files and mimeapps.list; nothing
// is listed or chosen here on its own. A choice is `simurvan defaults set
// KIND ID`: the row shows it at once, then the list is read again so it
// says what the files say. Each call is stopped after a few seconds, so
// the page never waits on it; the last list read stays shown meanwhile.
Singleton {
    id: root

    property var rows: []
    property bool loaded: false
    // Why the last list could not be read, in its own words; "" when it
    // was. The page says it and offers to read it again.
    property string listFailed: ""
    // The kind whose choice is being written, "" when none.
    property string busy: ""
    // What went wrong with the last choice, in its own words; "" when fine.
    property string failed: ""
    // The kind just chosen, for the row to say "Kept".
    signal kept(string kind)

    function load() {
        if (lister.running) {
            lister.again = true;
            return;
        }
        root.listFailed = "";
        lister.running = true;
        limit.restart();
    }

    function rowOf(kind) {
        for (let i = 0; i < root.rows.length; i++)
            if (root.rows[i].kind === kind)
                return root.rows[i];
        return null;
    }

    function set(kind, id) {
        const r = root.rowOf(kind);
        if (!r || setter.running)
            return;
        const app = r.candidates.find(c => c.id === id);
        if (!app)
            return;
        root.failed = "";
        // Shown at once; the files say the rest when the list comes back.
        root.rows = root.rows.map(x => x.kind === kind ? Object.assign({}, x, {
                default: app,
                missing: "",
                mixed: false
            }) : x);
        root.busy = kind;
        setter.kind = kind;
        setter.command = ["simurvan", "defaults", "set", kind, id];
        setter.running = true;
        limit.restart();
    }

    Process {
        id: lister
        property bool again: false
        command: ["simurvan", "defaults", "list", "--json"]
        stdout: StdioCollector {
            id: listerOut
        }
        stderr: StdioCollector {
            id: listerErr
        }
        onExited: code => {
            const got = DefaultsList.readList(code, listerOut.text, listerErr.text);
            if (got.rows !== null) {
                root.rows = got.rows;
                root.loaded = true;
            }
            root.listFailed = got.failed;
            if (lister.again) {
                lister.again = false;
                root.load();
            }
        }
    }
    Process {
        id: setter
        property string kind: ""
        stderr: StdioCollector {
            id: setterErr
        }
        onExited: code => {
            root.busy = "";
            if (code === 0)
                root.kept(setter.kind);
            else
                root.failed = DefaultsList.errorWords(setterErr.text, "The choice could not be kept");
            root.load();
        }
    }
    // Never a wait: a call still running after this is stopped, and the
    // page keeps what it showed.
    Timer {
        id: limit
        interval: 5000
        onTriggered: {
            if (lister.running)
                lister.running = false;
            // Its end says it could not be kept, and reads the list again.
            if (setter.running)
                setter.running = false;
        }
    }
}
