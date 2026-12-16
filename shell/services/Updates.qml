pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Updates and earlier systems (ADR 0210). `simurvan update --dry-run
// --json` lists the upgrades without root; updating, listing the earlier
// systems and rolling back need root, so they run through pkexec and the
// polkit agent asks for the password. Nothing here writes a file: the CLI
// takes its snapshots, checks the result and undoes a broken update.
Singleton {
    id: root

    property var packages: []          // [{ name, from, to }]
    property bool checking: false
    property bool checked: false
    property date checkedAt: new Date(0)
    property string error: ""

    property bool updating: false
    property string progress: ""       // the last line the update printed
    property bool restart: false       // a new kernel or an earlier system waits for a restart

    property var snapshots: []         // [{ number, date, kind, pre, description }], newest first
    property bool snapshotsLoaded: false
    property bool loadingSnapshots: false
    property int rollingBack: -1

    signal done(string what)           // "updated", "uptodate", "rolledback"

    // The earlier systems a person rolls back to: the system before each
    // update, and the one as installed.
    readonly property var earlier: snapshots.filter(s => s.kind === "before" || s.description === "Simurvan as installed")

    function check() {
        if (checking || updating)
            return;
        root.error = "";
        root.checking = true;
        checker.running = true;
    }
    function update() {
        if (updating || checking)
            return;
        root.error = "";
        root.progress = "";
        root.updating = true;
        updater.running = true;
    }
    function loadSnapshots() {
        if (loadingSnapshots)
            return;
        root.error = "";
        root.loadingSnapshots = true;
        lister.running = true;
    }
    function rollback(n) {
        if (rollingBack >= 0 || updating)
            return;
        root.error = "";
        root.rollingBack = n;
        roller.command = ["pkexec", "simurvan", "rollback", String(n)];
        roller.running = true;
    }
    // The last line of what a command said on stderr, for one line of error.
    function lastLine(t, fallback) {
        const lines = t.trim().split("\n").filter(l => l.trim() !== "");
        const l = lines.length > 0 ? lines[lines.length - 1].replace(/^error:\s*/, "") : "";
        return l !== "" ? l : fallback;
    }

    Process {
        id: checker
        command: ["simurvan", "update", "--dry-run", "--json"]
        stdout: StdioCollector {
            id: checkOut
        }
        stderr: StdioCollector {
            id: checkErr
        }
        onExited: code => {
            root.checking = false;
            root.checkedAt = new Date();
            if (code !== 0) {
                root.error = root.lastLine(checkErr.text, "Could not check for updates");
                return;
            }
            try {
                root.packages = JSON.parse(checkOut.text).packages || [];
                root.checked = true;
            } catch (e) {
                root.error = "Could not read the list of updates";
            }
        }
    }
    Process {
        id: updater
        command: ["pkexec", "simurvan", "update", "-y"]
        stdout: SplitParser {
            onRead: line => {
                if (line.trim() !== "")
                    root.progress = line.trim();
            }
        }
        stderr: StdioCollector {
            id: updErr
        }
        onExited: code => {
            root.updating = false;
            const said = root.progress + "\n" + updErr.text;
            // pkexec: 126 the password was not given, 127 not allowed.
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0 && code !== 4) {
                root.error = root.lastLine(updErr.text, "The update stopped; nothing was changed");
                return;
            }
            if (/reboot|restart/i.test(said))
                root.restart = true;
            root.packages = [];
            root.done("updated");
            root.check();
        }
    }
    Process {
        id: lister
        command: ["pkexec", "simurvan", "rollback", "--list", "--json"]
        stdout: StdioCollector {
            id: listOut
        }
        stderr: StdioCollector {
            id: listErr
        }
        onExited: code => {
            root.loadingSnapshots = false;
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0) {
                root.error = root.lastLine(listErr.text, "Could not read the earlier systems");
                return;
            }
            try {
                root.snapshots = (JSON.parse(listOut.text) || []).slice().reverse();
                root.snapshotsLoaded = true;
            } catch (e) {
                root.error = "Could not read the earlier systems";
            }
        }
    }
    Process {
        id: roller
        command: []
        stderr: StdioCollector {
            id: rollErr
        }
        onExited: code => {
            root.rollingBack = -1;
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0) {
                root.error = root.lastLine(rollErr.text, "Could not roll back; nothing was changed");
                return;
            }
            root.restart = true;
            root.done("rolledback");
        }
    }
}
