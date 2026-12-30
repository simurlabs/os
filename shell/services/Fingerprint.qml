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
    // The lock screen reads whether a finger is set from a file kept by
    // lock-fingerprint (ADR 0379): asked again whenever this list changes,
    // so a finger set or taken away here counts at the next lock.
    onEnrolledChanged: Quickshell.execDetached(["/usr/share/simurvan/bin/lock-fingerprint", "refresh"])
    readonly property string user: Quickshell.env("USER") || ""

    // The room (Fingerprint.js's step() keeps it: one state, and only the
    // actions a step returns run): the finger being set, where it is, the
    // stages read, and why the last touch was not used.
    property var room: Logic.closed
    readonly property string finger: room.finger
    readonly property string state: room.state
    readonly property int done: room.done
    readonly property string why: room.why
    // What the room draws: the parts read and the part to lay next.
    readonly property int partsRead: Logic.read(done, steps)
    readonly property int nextPart: Logic.running(state) ? Logic.next(done, steps) : -1
    readonly property var lines: Logic.words(state, done, steps, why, finger)
    // What the person can do now.
    readonly property bool canSet: state === "read" || state === "kept"
    readonly property bool canAgain: state === "read" || state === "kept" || state === "failed" || state === "unlisted"

    function dispatch(ev) {
        const was = root.room;
        const r = Logic.step(was, ev, root.steps);
        root.room = r.next;
        for (const a of r.actions) {
            if (a === "show")
                Ui.fingerprint(true);
            else if (a === "close")
                Ui.fingerprint(false);
            else if (a === "enrol")
                root.startEnrol();
            else if (a === "stop")
                root.stopEnrol();
            else if (a === "remove")
                forget.running = true;
            else if (a === "list")
                root.list();
            else if (a === "warn")
                Quickshell.execDetached(["notify-send", "--app-name=Simurvan", "The fingerprint is still kept", Logic.fingerName(was.finger) + " could not be taken away. fprintd-delete " + root.user + " -f " + was.finger + " removes it."]);
        }
    }

    // The room (Ui.fingerprintOpen): a new finger, the first not set in a
    // list read now (step() chooses it once fprintd-list answers).
    function open() {
        if (!root.hasReader)
            return;
        root.dispatch({
            kind: "open"
        });
    }
    function set() {
        root.dispatch({
            kind: "set"
        });
    }
    function again() {
        root.dispatch({
            kind: "again"
        });
    }
    function cancel() {
        root.dispatch({
            kind: "leave"
        });
    }
    // Another surface opening closes the room (ADR 0251's rule): the room's
    // own close comes with the state already closed, so it is nothing here.
    Connections {
        target: Ui
        function onFingerprintOpenChanged() {
            if (!Ui.fingerprintOpen)
                root.dispatch({
                    kind: "hidden"
                });
        }
    }

    // fprintd-enroll: a new one starts only once the one before has ended,
    // so the end of a stopped reading is never taken for the new one's.
    property bool enrolNext: false
    function startEnrol() {
        if (enrol.running) {
            root.enrolNext = true;
            enrol.running = false;
        } else {
            enrol.running = true;
        }
    }
    function stopEnrol() {
        root.enrolNext = false;
        enrol.running = false;
    }

    // fprintd-list; asked again while it runs, it runs once more after, so
    // the list always ends up read after the last change.
    property bool listNext: false
    function list() {
        if (root.user === "")
            return;
        if (lister.running)
            root.listNext = true;
        else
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
        onExited: code => {
            // Asked again while it ran: only the run after the last change
            // counts, for the menu and for the room.
            if (root.listNext) {
                root.listNext = false;
                lister.running = true;
                return;
            }
            const ok = code === 0;
            const set = ok ? Logic.enrolled(listerOut.text) : [];
            // A list that failed says nothing: the fingers known stay.
            if (ok)
                root.enrolled = set;
            root.dispatch({
                kind: "listed",
                ok: ok,
                fingers: set
            });
        }
    }
    Process {
        id: enrol
        command: ["fprintd-enroll", "-f", root.finger]
        stdout: SplitParser {
            onRead: line => {
                if (!root.enrolNext)
                    root.dispatch({
                        kind: "line",
                        line: line
                    });
            }
        }
        onExited: {
            if (root.enrolNext) {
                root.enrolNext = false;
                enrol.running = true;
                return;
            }
            root.dispatch({
                kind: "enrolEnded"
            });
        }
    }
    // fprintd-delete: its exit code says whether the print is gone; a
    // refused password or a reader gone leaves it kept, and the room says so.
    Process {
        id: forget
        command: ["fprintd-delete", root.user, "-f", root.finger]
        onExited: code => root.dispatch({
                kind: "removed",
                ok: code === 0
            })
    }
}
