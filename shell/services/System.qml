pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The Update and System groups' actions, About and Date and time (ADR
// 0218). Everything is done by `simurvan system ...` (crates/simurvan-cli,
// system_panel.rs): the shell only starts it and shows what it said, as a
// notification. Nothing here runs as root; what needs it goes through the
// system service that owns it, which asks for the password (polkit).
Singleton {
    id: root

    // `simurvan system about`, read once at start and again when About opens.
    property var about: ({})
    property bool aboutLoaded: false
    readonly property bool canHibernate: about.can_hibernate === true
    readonly property bool canFirmwareSetup: about.can_firmware_setup === true

    // `simurvan system time`.
    property string timezone: ""
    property bool ntp: false
    property bool synced: false
    property var zones: []
    property bool timeLoaded: false

    // The action running now ("" when none): one at a time.
    property string busy: ""

    // A menu entry with `when` shows only when the machine can do it.
    function can(when) {
        if (!when)
            return true;
        if (when === "hibernate")
            return root.canHibernate;
        if (when === "firmware")
            return root.canFirmwareSetup;
        if (when === "fingerprint")
            return Fingerprint.hasReader;
        return false;
    }

    function loadAbout() {
        if (!aboutProc.running)
            aboutProc.running = true;
    }
    function loadTime() {
        if (!timeProc.running)
            timeProc.running = true;
    }
    // One of `simurvan system`'s actions, by its subcommand name.
    readonly property var actions: ["time-sync", "timezone", "wifi-restart", "bluetooth-restart", "sound-restart", "shell-restart", "password", "doctor", "firmware-setup"]
    function run(name, arg) {
        if (root.busy !== "" || root.actions.indexOf(name) < 0)
            return;
        // It stops this shell, so it must not be this shell's child.
        if (name === "shell-restart") {
            Quickshell.execDetached(["simurvan", "system", "shell-restart"]);
            return;
        }
        root.busy = name;
        actProc.command = arg !== undefined ? ["simurvan", "system", name, String(arg)] : ["simurvan", "system", name];
        actProc.running = true;
    }
    function say(title, body) {
        const cmd = ["notify-send", "--app-name=Simurvan", title];
        if (body !== "")
            cmd.push(body);
        Quickshell.execDetached(cmd);
    }

    Component.onCompleted: loadAbout()

    Process {
        id: aboutProc
        command: ["simurvan", "system", "about"]
        stdout: StdioCollector {
            id: aboutOut
        }
        onExited: code => {
            if (code !== 0)
                return;
            try {
                root.about = JSON.parse(aboutOut.text) || {};
                root.aboutLoaded = true;
            } catch (e) {
                console.warn("simurvan system about: " + e);
            }
        }
    }
    Process {
        id: timeProc
        command: ["simurvan", "system", "time"]
        stdout: StdioCollector {
            id: timeOut
        }
        onExited: code => {
            if (code !== 0)
                return;
            try {
                const t = JSON.parse(timeOut.text) || {};
                root.timezone = t.timezone || "";
                root.ntp = t.ntp === true;
                root.synced = t.synced === true;
                root.zones = t.zones || [];
                root.timeLoaded = true;
            } catch (e) {
                console.warn("simurvan system time: " + e);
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
            if (code === 0) {
                // "title\tbody"; the terminals say nothing more here.
                const [title, body] = (actOut.text.trim() + "\t").split("\t");
                if (name !== "password" && name !== "doctor" && title !== "")
                    root.say(title, body || "");
            } else {
                // "error: title: body"
                const line = actErr.text.trim().split("\n").filter(l => l.startsWith("error: ")).pop() || "";
                const rest = line.replace(/^error:\s*/, "");
                const at = rest.indexOf(": ");
                root.say(at > 0 ? rest.slice(0, at) : "That did not work", at > 0 ? rest.slice(at + 2) : rest);
            }
            if (name === "timezone" || name === "time-sync")
                root.loadTime();
        }
    }
}
