pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pipewire

// The switches the bar shows all the time (ADR 0190): keep the screen
// awake, the microphone, the screenshot and the screen recording. Do not
// disturb and night light live in Status (simurvan runs them). Nothing is
// hidden behind a panel: each has its cell, its letter in bar mode
// (SUPER+X) and says what it is doing.
Singleton {
    id: root

    // ---- Keep awake: an idle inhibitor held while on. hypridle honours
    // logind's inhibitors, so neither the dim, the lock nor the sleep come.
    property bool keepAwake: false
    function toggleKeepAwake() { keepAwake = !keepAwake; }
    Process {
        running: root.keepAwake
        command: ["systemd-inhibit", "--what=idle", "--who=Simurvan", "--why=Keep awake (the bar)", "--mode=block", "sleep", "infinity"]
    }

    // ---- The microphone: the default source, muted or not, and whether
    // an app is listening to it now (its links).
    readonly property var source: Pipewire.defaultAudioSource
    PwObjectTracker { objects: [root.source] }
    readonly property bool hasMic: source !== null && source.audio !== null
    readonly property bool micMuted: hasMic && source.audio.muted
    function toggleMic() { if (hasMic) source.audio.muted = !source.audio.muted; }
    PwNodeLinkTracker { id: listeners; node: root.source }
    readonly property bool micInUse: hasMic && listeners.linkGroups.length > 0

    // ---- Screenshot: pick an area, saved to ~/Pictures/Screenshots and
    // copied. Esc while picking cancels.
    readonly property string shotDir: (Quickshell.env("XDG_PICTURES_DIR") || (Quickshell.env("HOME") + "/Pictures")) + "/Screenshots"
    property string lastShot: ""
    function screenshot(whole) {
        if (shooter.running) return;
        const name = shotDir + "/" + Qt.formatDateTime(new Date(), "yyyy-MM-dd_HH-mm-ss") + ".png";
        // A Process takes no shell: the area comes from slurp on stdout
        // through a small sh with the path as $1, never in the string.
        shooter.command = ["sh", "-c", whole
            ? 'mkdir -p "$(dirname "$1")" && grim "$1" && wl-copy < "$1"'
            : 'mkdir -p "$(dirname "$1")" && g=$(slurp) && grim -g "$g" "$1" && wl-copy < "$1"', "screenshot", name];
        shooter.target = name;
        shooter.running = true;
    }
    Process {
        id: shooter
        property string target: ""
        onExited: code => { if (code === 0) root.lastShot = target; }
    }

    // ---- Screen recording, with wf-recorder when it is installed: the
    // cell turns red and counts; a second press stops and keeps the file
    // in ~/Videos.
    property bool canRecord: false
    property bool recording: recorder.running
    property double recordStart: 0
    property string lastRecording: ""
    readonly property string videoDir: (Quickshell.env("XDG_VIDEOS_DIR") || (Quickshell.env("HOME") + "/Videos"))
    // An area (slurp), or with `output` the whole of that screen (ADR
    // 0341): the screen the shelf was opened on, carried here, never looked
    // up later; a name that is not one of the screens records nothing.
    function toggleRecord(output) {
        if (recorder.running) { recorder.signal(2); return; }
        if (!canRecord) return;
        const whole = typeof output === "string" && output !== "";
        if (whole && !Quickshell.screens.some(s => s.name === output)) return;
        const name = videoDir + "/" + Qt.formatDateTime(new Date(), "yyyy-MM-dd_HH-mm-ss") + ".mp4";
        recorder.command = whole
            ? ["sh", "-c", 'mkdir -p "$(dirname "$1")" && exec wf-recorder -o "$2" -f "$1"', "record", name, output]
            : ["sh", "-c", 'mkdir -p "$(dirname "$1")" && g=$(slurp) && exec wf-recorder -g "$g" -f "$1"', "record", name];
        recorder.target = name;
        root.recordStart = Date.now();
        recorder.running = true;
    }
    Process {
        id: recorder
        property string target: ""
        onExited: code => { root.lastRecording = target; root.recordStart = 0; }
    }
    Process {
        running: true
        command: ["sh", "-c", "command -v wf-recorder >/dev/null"]
        onExited: code => root.canRecord = code === 0
    }
    // The time the recording has run, m:ss, for the cell.
    property string recordTime: "0:00"
    Timer {
        interval: 1000
        repeat: true
        running: root.recording
        triggeredOnStart: true
        onTriggered: {
            const s = Math.max(0, Math.floor((Date.now() - root.recordStart) / 1000));
            root.recordTime = Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
        }
    }

    // ---- A colour from the screen (ADR 0341), with hyprpicker when it is
    // installed: the hex is copied.
    property bool canPick: false
    Process {
        running: true
        command: ["sh", "-c", "command -v hyprpicker >/dev/null"]
        onExited: code => root.canPick = code === 0
    }
    Process {
        id: picker
        command: ["hyprpicker", "--autocopy", "--format=hex"]
    }
    function pickColour() {
        if (root.canPick && !picker.running) picker.running = true;
    }
}
