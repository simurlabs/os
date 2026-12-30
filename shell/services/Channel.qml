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
    // Said once a switch went through, for the page to close its box; a
    // failed one leaves `error` set and the box open.
    signal followed(string id)
    // A read asked for while one runs: started when it ends, so the last
    // ask always wins and an old answer never stands for a new one.
    property string nextPeek: ""
    property bool refreshAgain: false

    function refresh() {
        if (getter.running)
            root.refreshAgain = true;
        else
            getter.running = true;
    }
    function peek(id) {
        root.peekId = id;
        root.peeked = ({});
        root.error = "";
        root.peeking = true;
        if (peeker.running) {
            root.nextPeek = id;
            return;
        }
        root.startPeek(id);
    }
    function startPeek(id) {
        root.nextPeek = "";
        peeker.reading = id;
        peeker.command = ["simurvan", "channel", "peek", id, "--json"];
        peeker.running = true;
    }
    // A choice behind this machine, or the same version: the channel only.
    function follow(id) {
        if (root.setting)
            return;
        root.error = "";
        root.setting = true;
        setter.target = id;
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
        onExited: {
            if (root.refreshAgain) {
                root.refreshAgain = false;
                getter.running = true;
            }
        }
    }
    Process {
        id: peeker
        property string reading: ""
        stdout: StdioCollector {
            id: peekOut
        }
        stderr: StdioCollector {
            id: peekErr
        }
        onExited: code => {
            // Another box opened meanwhile: this answer is not its.
            if (root.nextPeek !== "") {
                root.startPeek(root.nextPeek);
                return;
            }
            if (peeker.reading !== root.peekId)
                return;
            let j = null;
            let why = "";
            if (code !== 0)
                why = (peekErr.text.trim().split("\n").pop()) || "Could not read the channel";
            else {
                try {
                    j = JSON.parse(peekOut.text);
                } catch (e) {
                    why = "Could not read the channel";
                }
                if (j && j.channel !== peeker.reading) {
                    j = null;
                    why = "Could not read the channel";
                }
            }
            root.error = why;
            root.peeked = j || ({ failed: true });
            root.peeking = false;
        }
    }
    Process {
        id: setter
        property string target: ""
        stderr: StdioCollector {
            id: setErr
        }
        onExited: code => {
            // The error first, then `setting`: whoever watches `setting`
            // sees the outcome already decided.
            if (code === 126 || code === 127)
                root.error = "Not allowed: the password was not given";
            else if (code !== 0)
                root.error = (setErr.text.trim().split("\n").pop()) || "The channel was not changed";
            else
                root.error = "";
            root.setting = false;
            root.refresh();
            if (code === 0)
                root.followed(setter.target);
        }
    }
}
