pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Drives plugged in (ADR 0316). `simurvan drives watch` mounts each drive
// UDisks2 says may be mounted without asking (a USB stick, a card; never
// the machine's own disks) and asks here for an encrypted one's
// passphrase. The shell starts it and keeps it running, as the Bluetooth
// agent.
//
// `asks` holds the encrypted drives waiting for a passphrase, oldest
// first; `unlock(id, passphrase)` or `leave(id)` answers one, and a
// drive pulled out takes its question away. The
// passphrase goes to the watcher on its stdin, and is not kept here.
// `mounted` is the last drive mounted ({device, label, path}).
Singleton {
    id: root

    property bool ready: false
    property var asks: []
    property var mounted: null
    property var failed: null

    function unlock(id, passphrase) {
        const p = String(passphrase);
        // A line is the answer; a passphrase with a line's end in it is
        // none the watcher could take whole.
        if (p === "" || p.indexOf("\n") >= 0 || p.indexOf("\r") >= 0)
            return false;
        if (!root.asks.some(a => a.id === id))
            return false;
        proc.write(id + " unlock " + p + "\n");
        root.asks = root.asks.filter(a => a.id !== id);
        return true;
    }
    function leave(id) {
        if (!root.asks.some(a => a.id === id))
            return;
        proc.write(id + " no\n");
        root.asks = root.asks.filter(a => a.id !== id);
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
            root.asks = [];
        } else if (m.ask === "unlock") {
            // ADR 0318: what the card says (the drive's name and size, and
            // whether its last passphrase was refused).
            root.asks = root.asks.concat([{
                    id: m.id,
                    device: m.device,
                    label: m.label,
                    name: m.name || "",
                    size: Number(m.size) || 0,
                    again: m.again === true
                }]);
        } else if (m.cancel !== undefined) {
            // Its drive was pulled out (0: every question, UDisks2 left).
            root.asks = m.cancel === 0 ? [] : root.asks.filter(a => a.id !== m.cancel);
        } else if (m.mounted) {
            root.mounted = m.mounted;
        } else if (m.failed) {
            root.failed = m.failed;
        }
    }

    Process {
        id: proc
        command: ["simurvan", "drives", "watch"]
        running: true
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: {
            root.ready = false;
            root.asks = [];
            again.start();
        }
    }
    // Started again after 3 s, then twice as long each time it ends before
    // it is ready, up to 5 min (no UDisks2 on a machine without it).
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
