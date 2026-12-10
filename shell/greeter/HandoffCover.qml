import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.services
import "Zafaran.js" as Z
import "Handoff.js" as H

// The desktop's cover (ADR 0074): the login screen's last picture, drawn
// again by the desktop's shell from its first frame, so the screen goes
// from the password to the desktop as one picture: Zafaran night, the
// Simurgh held (gilt, still) where the login screen drew it, and under it
// the progress line, now filled by the desktop's own start (Handoff.js:
// the compositor, the shell, the colours, the wallpaper, the island and
// the rail, on every screen). When every step is seen the cover fades in
// one monotonic cross-fade (250 ms) to the desktop, already complete
// beneath it: the wallpaper, the island and the rail appear together,
// never a bar alone, never a blank screen.
//
// At logout (Ui.logout, the power page) the same cover fades in over the
// desktop with the line full, and once it covers every screen Hyprland is
// asked to exit; it leaves that frame on the screen (SIMURVAN_LEAVE_FRAME,
// bin/leave-frame) for the login screen, which rises out of the night.
//
// Only in a session greetd started (bin/session sets SIMURVAN_HANDOFF=1),
// once a session: a shell started again later (shell-watch, by hand)
// finds $XDG_RUNTIME_DIR/simurvan-handoff-done and shows no cover. A
// cover that waits longer than Handoff.coverLimit (8 s) goes all the same.
// It takes no input: the person can type and click from its first frame.
//
// When it goes it logs one line (journalctl -t simurvan-handoff), the
// speed of this login on any machine: "SIMURVAN-HANDOFF enter-to-desktop=MS
// steps=NAME:MS,... limit=no|yes first=MS" from Return on the login screen
// (SIMURVAN_ENTER_AT, which the login screen hands greetd) to the desktop's
// first complete frame, when each step came, and (first=) when the
// desktop's first frame, the cover's, was on every screen.
Scope {
    id: root

    readonly property int motion: Theme.motion
    readonly property string runDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
    readonly property bool handoff: Quickshell.env("SIMURVAN_HANDOFF") === "1"
    readonly property real enterAt: parseFloat(Quickshell.env("SIMURVAN_ENTER_AT") || "0") || 0

    // Read before any window exists, as shell.qml reads its test switch.
    property bool done: false
    FileView {
        id: doneFile
        path: root.runDir + "/simurvan-handoff-done"
        blockLoading: true
        printErrors: false
        onLoaded: root.done = true
    }
    Component.onCompleted: {
        doneFile.text();
        if (root.handoff && !root.done) {
            Ui.handoffStep("shell");
            limit.start();
        } else {
            // No cover: nothing to wait for (a shell started again later).
            Ui.releaseDesktop();
        }
    }

    // The steps: the login screen's (it handed them on by starting this
    // session), and the desktop's own.
    readonly property var seen: {
        const s = Object.assign({}, Ui.handoffSeen);
        for (const g of H.greeterSteps)
            s[g] = true;
        if (Theme.ready)
            s.theme = true;
        return s;
    }
    property real progress: 0
    onSeenChanged: progress = H.shown(progress, seen)
    readonly property bool complete: H.complete(seen)

    // up: drawn at once (the start); revealing: fading to the desktop;
    // gone: off the screen; covering: fading in at logout.
    property string phase: handoff && !done ? "up" : "gone"
    onCompleteChanged: if (complete && phase === "up") settle.restart()
    onPhaseChanged: {
        // Past its first phase the cover no longer holds the desktop back.
        if (phase !== "up")
            Ui.releaseDesktop();
        if (phase === "revealing")
            reveal();
    }

    // Two frames after the last step, so what was just made is drawn.
    Timer {
        id: settle
        interval: 34
        onTriggered: root.phase = "revealing"
    }
    Timer {
        id: limit
        interval: H.coverLimit
        onTriggered: if (root.phase === "up") root.phase = "revealing"
    }

    function reveal() {
        fadeOut.start();
    }
    // The desktop's first complete frame is on the screen: the speed line.
    function revealed() {
        const now = Date.now();
        const steps = [];
        for (const st of H.steps) {
            const at = Ui.handoffAt[st.name];
            if (at && root.enterAt > 0)
                steps.push(st.name + ":" + Math.round(at - root.enterAt));
        }
        const total = root.enterAt > 0 ? String(Math.round(now - root.enterAt)) : "unknown";
        // first=: from Return to the desktop's first frame (the cover's)
        // swapped on every screen (Ui.coverDrawn).
        const drawn = Ui.handoffAt.drawn;
        const first = drawn && root.enterAt > 0 ? String(Math.round(drawn - root.enterAt)) : "unknown";
        speedLog.command = ["systemd-cat", "-t", "simurvan-handoff", "--", "echo",
            "SIMURVAN-HANDOFF enter-to-desktop=" + total + " steps=" + steps.join(",") + " limit=" + (root.complete ? "no" : "yes") + " first=" + first];
        speedLog.running = true;
        doneMark.running = true;
        root.phase = "gone";
    }
    Process { id: speedLog }
    Process {
        id: doneMark
        command: ["touch", root.runDir + "/simurvan-handoff-done"]
    }

    // The cover's strength, one number for every screen: 1 up, falling to
    // 0 once (monotonic), rising to 1 once at logout.
    property real strength: phase === "gone" ? 0 : 1
    NumberAnimation {
        id: fadeOut
        target: root
        property: "strength"
        from: 1
        to: 0
        duration: H.fadeDuration(root.motion)
        easing.type: Easing.InOutSine
        onFinished: root.revealed()
    }

    // Logout: the cover comes back, then Hyprland exits under it.
    Connections {
        target: Ui
        function onLeavingChanged() {
            if (!Ui.leaving)
                return;
            fadeOut.stop();
            root.progress = 1;
            root.strength = 0;
            root.phase = "covering";
            fadeIn.start();
        }
    }
    NumberAnimation {
        id: fadeIn
        target: root
        property: "strength"
        from: 0
        to: 1
        duration: H.fadeDuration(root.motion)
        easing.type: Easing.InOutSine
        onFinished: leave.running = true
    }
    Process {
        id: leave
        command: ["hyprctl", "dispatch", "hl.dsp.exit()"]
    }

    readonly property var primaryScreen: {
        let best = null;
        for (const s of Quickshell.screens) {
            if (best === null || s.x < best.x || (s.x === best.x && s.y < best.y))
                best = s;
        }
        return best;
    }

    Variants {
        model: root.phase === "gone" ? [] : Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            readonly property bool primary: modelData === root.primaryScreen

            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "simurvan-cover"
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            // No input: clicks and keys reach the desktop beneath.
            mask: Region {}
            color: "transparent"

            Component.onCompleted: if (root.phase === "up") Ui.handoffStep("compositor")
            // Its first frame swapped on this screen: the desktop beneath
            // may draw now (Ui.desktopHeld), never before the cover.
            Connections {
                target: face.Window.window
                ignoreUnknownSignals: true
                function onFrameSwapped() {
                    if (root.phase === "up")
                        Ui.coverDrawn(win.modelData.name);
                }
            }

            Item {
                id: face
                anchors.fill: parent
                opacity: root.strength
                readonly property var layout: Z.layout(width, height)

                Rectangle {
                    anchors.fill: parent
                    color: Z.night
                }
                Simurgh {
                    visible: win.primary
                    x: face.layout.x
                    y: face.layout.y
                    width: face.layout.width
                    height: face.layout.height
                    motion: root.motion
                    breathing: false
                    held: true
                }
                // The track and its fill, where the login screen's field
                // became them (Hairline.qml, Handoff.trackWidth).
                Item {
                    id: track
                    visible: win.primary
                    width: H.trackWidth(face.layout)
                    height: 1
                    x: Math.round(face.width / 2 - width / 2)
                    y: face.layout.lineY
                    Image {
                        anchors.fill: parent
                        source: "art/line.png"
                        smooth: true
                        opacity: 0.3
                    }
                    Item {
                        width: Math.round(track.width * root.progress)
                        height: 1
                        clip: true
                        Behavior on width { enabled: root.motion > 0; NumberAnimation { duration: H.fillDuration(root.motion); easing.type: Easing.OutCubic } }
                        Image {
                            width: track.width
                            height: 1
                            source: "art/line.png"
                            smooth: true
                        }
                    }
                }
            }
        }
    }
}
