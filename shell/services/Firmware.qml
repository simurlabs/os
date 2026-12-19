pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// Firmware (ADR 0221): each device's firmware version, and updates from its
// maker through fwupd once the person says yes. Everything is done by
// `simurvan firmware ...` (crates/simurvan-system, firmware.rs): the shell
// only starts it and shows what it said. Reading needs no network and no
// root; turning updates on or off and applying one go through pkexec, which
// asks for the password. Nothing here asks the LVFS on its own.
Singleton {
    id: root

    // `simurvan firmware status`, read when the panel opens and after each
    // change.
    property var st: ({})
    property bool loaded: false
    readonly property var devices: root.st.devices || []
    readonly property var notes: root.st.notes || []
    readonly property string consent: root.st.consent || "not-asked"
    readonly property bool on: root.consent === "yes"
    readonly property int updates: root.st.updates || 0

    // The action running now ("" when none): one at a time.
    property string busy: ""
    // The device whose update is being applied.
    property string updating: ""

    function load() {
        if (!statusProc.running)
            statusProc.running = true;
    }
    function setConsent(yes) {
        root.start("consent", ["pkexec", "simurvan", "firmware", "consent", yes ? "on" : "off"]);
    }
    function refresh() {
        root.start("refresh", ["simurvan", "firmware", "refresh"]);
    }
    // Only a device id as fwupd makes them reaches the command.
    function update(id) {
        if (!/^[0-9a-fA-F]{40}$/.test(String(id)))
            return;
        if (root.busy !== "")
            return;
        root.updating = String(id);
        root.start("update", ["pkexec", "simurvan", "firmware", "update", String(id), "--yes"]);
    }
    function start(name, cmd) {
        if (root.busy !== "")
            return;
        root.busy = name;
        actProc.command = cmd;
        actProc.running = true;
    }
    function say(title, body) {
        const cmd = ["notify-send", "--app-name=Simurvan", title];
        if (body !== "")
            cmd.push(body);
        Quickshell.execDetached(cmd);
    }

    Process {
        id: statusProc
        command: ["simurvan", "firmware", "status"]
        stdout: StdioCollector {
            id: statusOut
        }
        onExited: code => {
            root.loaded = true;
            if (code !== 0) {
                root.st = {
                    problem: "simurvan firmware status did not answer."
                };
                return;
            }
            try {
                root.st = JSON.parse(statusOut.text) || {};
            } catch (e) {
                root.st = {
                    problem: "simurvan firmware status said what the shell does not read."
                };
            }
        }
    }
    Process {
        id: actProc
        command: []
        stdout: StdioCollector {
            id: actOut
        }
        stderr: StdioCollector {
            id: actErr
        }
        onExited: code => {
            const name = root.busy;
            root.busy = "";
            root.updating = "";
            const titles = {
                consent: "Firmware updates",
                refresh: "Firmware list",
                update: "Firmware update"
            };
            if (code === 0) {
                root.say(titles[name] || "Firmware", actOut.text.trim().split("\n").pop() || "");
            } else if (code === 126)
            // pkexec: the password was not given; nothing changed.
            {} else {
                const line = actErr.text.trim().split("\n").filter(l => l.startsWith("error: ")).pop() || "";
                root.say((titles[name] || "Firmware") + ": not done", line.replace(/^error:\s*/, ""));
            }
            root.load();
        }
    }
}
