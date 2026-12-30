pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The update channel (ADR 0374): Stable, Release candidate or Edge. Read
// when the menu's Channel page opens (`simurvan channel --json`); what a
// choice would mean is read when its box opens (`simurvan channel peek`),
// before anything changes. Moving to a newer version is one password:
// the Updates panel runs `simurvan update --channel`. Moving to a channel
// behind this machine changes only the channel (`simurvan channel set`):
// nothing installed is taken back.
Singleton {
    id: root
    property bool loaded: false
    property string channel: ""      // stable | rc | edge, "" for none of them
    property string version: ""      // the Simurvan here, as people read it
    // The box's channel and what it would mean: { published, version,
    // have, then: newer | same | older }, empty while it is read.
    property string peekId: ""
    property var peeked: ({})
    property bool peeking: false
    property bool setting: false
    property string error: ""

    function refresh() {
        if (!getter.running)
            getter.running = true;
    }
    function peek(id) {
        root.peekId = id;
        root.peeked = ({});
        root.error = "";
        root.peeking = true;
        peeker.command = ["simurvan", "channel", "peek", id, "--json"];
        peeker.running = true;
    }
    // A choice behind this machine, or the same version: the channel only.
    function follow(id) {
        root.error = "";
        root.setting = true;
        setter.command = ["pkexec", "simurvan", "channel", "set", id];
        setter.running = true;
    }

    Process {
        id: getter
        command: ["simurvan", "channel", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const j = JSON.parse(text);
                    root.channel = j.channel || "";
                    root.version = j.version || "";
                    root.loaded = true;
                } catch (e) {}
            }
        }
    }
    Process {
        id: peeker
        stdout: StdioCollector {
            id: peekOut
        }
        stderr: StdioCollector {
            id: peekErr
        }
        onExited: code => {
            root.peeking = false;
            if (code !== 0) {
                root.error = (peekErr.text.trim().split("\n").pop()) || "Could not read the channel";
                return;
            }
            try {
                root.peeked = JSON.parse(peekOut.text);
            } catch (e) {
                root.error = "Could not read the channel";
            }
        }
    }
    Process {
        id: setter
        stderr: StdioCollector {
            id: setErr
        }
        onExited: code => {
            root.setting = false;
            if (code === 126 || code === 127)
                root.error = "Not allowed: the password was not given";
            else if (code !== 0)
                root.error = (setErr.text.trim().split("\n").pop()) || "The channel was not changed";
            root.refresh();
        }
    }
}
