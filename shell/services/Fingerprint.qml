pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "Fingerprint.js" as Logic

// The fingerprint reader and the Fingerprint room (ADR 0325). fprintd
// does the work: the reader comes from its Manager over the system bus
// (busctl), a finger is set with fprintd-enroll, whose lines say each
// stage, and taken away with fprintd-delete. Nothing here runs as root;
// fprintd asks for the password itself when its policy wants one (our
// polkit card, ADR 0323).
Singleton {
    id: root

    // The machine's reader ("" when it has none) and its stages per print.
    property string device: ""
    readonly property bool hasReader: device !== ""
    property int stages: 0
    // A reader that did not say: ten, a common count.
    readonly property int steps: stages > 0 ? stages : 10
    // The fingers set for this person, fprintd's names.
    property var enrolled: []
    readonly property string user: Quickshell.env("USER") || ""

    // The room: the finger being set, where it is ("starting", "reading",
    // "retry", "read", "failed"), the stages read, and why the last touch
    // was not used.
    property string finger: ""
    property string state: ""
    property int done: 0
    property string why: ""
    // What the room draws: the parts read and the part to lay next.
    readonly property int partsRead: Logic.read(done, steps)
    readonly property int nextPart: state === "read" ? -1 : Logic.next(done, steps)
    readonly property var lines: Logic.words(state, done, steps, why, finger)

    // The room (Ui.fingerprintOpen): a new finger, the first not set.
    function open() {
        if (!root.hasReader)
            return;
        root.finger = Logic.nextFinger(root.enrolled);
        if (root.finger === "")
            return;
        Ui.fingerprint(true);
        root.start();
    }
    function start() {
        root.done = 0;
        root.why = "";
        root.state = "starting";
        enrol.running = false;
        enrol.running = true;
    }
    // Set: the print stays, the room closes.
    function set() {
        if (root.state !== "read")
            return;
        root.state = "";
        Ui.fingerprint(false);
        root.list();
    }
    // Read again: the print just made goes, and the same finger is read
    // from the start.
    function again() {
        if (root.state !== "read" && root.state !== "failed")
            return;
        if (root.state === "read") {
            root.afterDelete = "again";
            forget.running = true;
        } else {
            root.start();
        }
    }
    // Leaving the room before Set keeps nothing: a print read but not set
    // goes, and a reading under way stops.
    function cancel() {
        const was = root.state;
        root.state = "";
        enrol.running = false;
        if (was === "read") {
            root.afterDelete = "";
            forget.running = true;
        }
        Ui.fingerprint(false);
    }
    property string afterDelete: ""
    // Another surface opening closes the room (ADR 0251's rule): as Esc.
    Connections {
        target: Ui
        function onFingerprintOpenChanged() {
            if (!Ui.fingerprintOpen && root.state !== "")
                root.cancel();
        }
    }

    function list() {
        if (root.user !== "" && !lister.running)
            lister.running = true;
    }

    // The reader, once at start: fprintd starts on this call (D-Bus
    // activation) and answers with its default device, or an error with none.
    Component.onCompleted: finder.running = true
    Process {
        id: finder
        command: ["busctl", "--system", "call", "net.reactivated.Fprint", "/net/reactivated/Fprint/Manager", "net.reactivated.Fprint.Manager", "GetDefaultDevice"]
        stdout: StdioCollector {
            id: finderOut
        }
        onExited: code => {
            root.device = code === 0 ? Logic.devicePath(finderOut.text) : "";
            if (root.device !== "") {
                stager.running = true;
                root.list();
            }
        }
    }
    Process {
        id: stager
        command: ["busctl", "--system", "get-property", "net.reactivated.Fprint", root.device, "net.reactivated.Fprint.Device", "num-enroll-stages"]
        stdout: StdioCollector {
            id: stagerOut
        }
        onExited: code => root.stages = code === 0 ? Logic.stagesOf(stagerOut.text) : 0
    }
    Process {
        id: lister
        command: ["fprintd-list", root.user]
        stdout: StdioCollector {
            id: listerOut
        }
        onExited: code => root.enrolled = code === 0 ? Logic.enrolled(listerOut.text) : []
    }
    Process {
        id: enrol
        command: ["fprintd-enroll", "-f", root.finger]
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: code => {
            // Ended without a word on the print: the reader stopped.
            if (root.state === "starting" || root.state === "reading" || root.state === "retry") {
                root.state = "failed";
                root.why = "";
            }
        }
    }
    function take(line) {
        if (/^Enrolling /.test(line) && root.state === "starting") {
            root.state = "reading";
            return;
        }
        const e = Logic.event(line);
        if (!e || root.state === "")
            return;
        if (e.kind === "passed") {
            root.done = Math.min(root.done + 1, root.steps - 1);
            root.state = "reading";
            root.why = "";
        } else if (e.kind === "retry") {
            root.state = "retry";
            root.why = e.why;
        } else if (e.kind === "done") {
            root.done = root.steps;
            root.state = "read";
            root.why = "";
        } else {
            root.state = "failed";
            root.why = e.why;
        }
    }
    Process {
        id: forget
        command: ["fprintd-delete", root.user, "-f", root.finger]
        onExited: {
            if (root.afterDelete === "again")
                root.start();
            root.afterDelete = "";
            root.list();
        }
    }
}
