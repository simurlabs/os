pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The Simurvan menu's Install section (ADR 0234): what can be added with
// one tap, from `simurvan apps list --json` (the list, what is installed,
// the size of the rest), and one job at a time through
// `pkexec simurvan apps add|remove`, whose lines show as it goes. Nothing
// here reads pacman or a file itself.
Singleton {
    id: root

    property var sections: []
    property var apps: []
    property bool loaded: false
    // The job running: { id, verb } ("add" or "remove"), else null.
    property var job: null
    // Its last line, as the command says it.
    property string line: ""
    // The last job's ending: "" while none, else a sentence.
    property string done: ""
    property bool failed: false

    function inSection(id) {
        return root.apps.filter(a => a.section === id);
    }
    function find(id) {
        return root.apps.find(a => a.id === id) || null;
    }
    function count(id) {
        return root.apps.filter(a => a.section === id && a.installed).length;
    }

    function refresh() {
        lister.running = true;
    }
    function add(id) {
        root.start(id, "add");
    }
    function remove(id) {
        root.start(id, "remove");
    }
    function start(id, verb) {
        if (root.job !== null || !root.find(id)) return;
        root.job = { id: id, verb: verb };
        root.line = "Asking for your password";
        root.done = "";
        root.failed = false;
        worker.command = ["pkexec", "simurvan", "apps", verb, id];
        worker.running = true;
    }

    Process {
        id: lister
        command: ["simurvan", "apps", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    root.sections = d.sections || [];
                    root.apps = d.apps || [];
                    root.loaded = true;
                } catch (e) {
                    root.loaded = true;
                }
            }
        }
    }

    Process {
        id: worker
        command: []
        stdout: SplitParser {
            onRead: data => {
                const l = data.trim();
                if (l !== "") root.line = l;
            }
        }
        stderr: SplitParser {
            onRead: data => {
                const l = data.trim();
                if (l !== "") root.line = l;
            }
        }
        onExited: (code, status) => {
            const a = root.find(root.job ? root.job.id : "");
            const name = a ? a.title : "";
            const adding = root.job && root.job.verb === "add";
            // pkexec: 126 the password was not given, 127 not allowed.
            if (code === 0) {
                root.failed = false;
                root.done = name + (adding ? " is installed" : " is removed");
            } else if (code === 126 || code === 127) {
                root.failed = true;
                root.done = "Not changed: no password was given";
            } else {
                root.failed = true;
                root.done = (adding ? "Could not install " : "Could not remove ") + name + (root.line !== "" ? ": " + root.line : "");
            }
            root.job = null;
            root.refresh();
        }
    }

    Component.onCompleted: refresh()
}
