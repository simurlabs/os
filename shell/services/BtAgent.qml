pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Bluetooth

// Bluetooth pairing (ADR 0264). BlueZ pairs only through an agent: a phone
// shows a code and waits for this computer to say it sees the same one.
// `simurvan bluetooth agent` is that agent; it hands each question here as
// a JSON line, and the Bluetooth panel opens to ask the person. Kept
// running from the shell's start; started again a moment after it stops.
Singleton {
    id: root

    // The open question, or null: { ask: confirm|authorize|service|pin|
    // passkey, id, name, address, path, passkey?, uuid? }, or a code to
    // type on the device: { show: passkey|pin, name, address, passkey|pin }.
    property var question: null
    // Registered with BlueZ as the default agent.
    property bool ready: false

    function answer(yes, value) {
        const q = root.question;
        if (!q || q.id === undefined)
            return;
        let line = q.id + (yes ? " yes" : " no");
        if (yes && value !== undefined && String(value).trim() !== "")
            line += " " + String(value).trim();
        proc.write(line + "\n");
        root.question = null;
    }
    // A code shown to type on the device goes when it pairs, or by Esc.
    function dismiss() {
        root.question = null;
    }

    function take(line) {
        let m;
        try {
            m = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (m.ready) {
            root.ready = true;
        } else if (m.waiting) {
            root.ready = false;
            root.question = null;
        } else if (m.ask || m.show) {
            // Looking for devices beside a pairing makes many adapters
            // (the AX201 among them) time out: stop it first.
            const a = Bluetooth.defaultAdapter;
            if (a && a.discovering)
                a.discovering = false;
            root.question = m;
            // The menu would cover the question and keep the keys: close it
            // first, as Menu.open() does.
            Ui.launcherOpen = false;
            Ui.open("bluetooth");
        } else if (m.cancel !== undefined) {
            if (root.question && (m.cancel === 0 || root.question.id === m.cancel))
                root.question = null;
        }
    }

    Process {
        id: proc
        command: ["simurvan", "bluetooth", "agent"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: {
            root.ready = false;
            root.question = null;
            again.start();
        }
    }
    // Started again after 3 s, then twice as long after each stop that
    // came before it was ready, up to 5 minutes: a machine with no system
    // bus (a container, a test run) must not start it every 3 s forever.
    property int wait: 3000
    onReadyChanged: if (root.ready) root.wait = 3000
    Timer {
        id: again
        interval: root.wait
        onTriggered: {
            proc.running = true;
            root.wait = Math.min(root.wait * 2, 300000);
        }
    }
}
