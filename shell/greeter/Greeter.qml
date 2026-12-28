import QtQuick
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Greetd
import qs.services
import "Conversation.js" as Conversation
import "People.js" as People
import "Zafaran.js" as Z
import "Handoff.js" as H
import "Screens.js" as Screens

// Simurvan's login screen (ADR 0014, its look ADR 0072), started through
// shell/greeter.qml. greetd runs it as the user `greeter` inside a minimal
// Hyprland (/usr/share/simurvan/greeter/hyprland.lua).
// The boot screen carried on: the Simurgh alone on Zafaran night,
// breathing, and under it one field, the boot screen's passphrase field
// (Hairline.qml). The person is already chosen; only the password is
// typed. Nothing else is on the screen: no clock, no name, no list. With
// no one to list (People.js), or after Ctrl+U, the field first takes a
// username, shown as typed (audit UI-5). A good
// password turns the field into a progress line in place, filled by what
// has really happened (ADR 0074, Handoff.js); greetd starts the desktop
// (/usr/share/simurvan/bin/session) and this screen leaves with the bird
// and its line still on the screen, for the desktop's cover to carry on.
// Other screens show only the night.
Scope {
    id: root

    // Who can log in (People.js): regular accounts with a login shell,
    // from /etc/passwd before the first frame, then from systemd's user
    // database (systemd-homed, and LDAP or SSSD through NSS).
    property var users: []
    property int userIndex: 0
    // Audit UI-5: a username typed into the field (no one listed, or
    // Ctrl+U), and whether Ctrl+U asked for one.
    property bool nameAsked: false
    property string typedName: ""
    readonly property bool askingName: phase === "idle" && (users.length === 0 || nameAsked) && typedName === ""
    readonly property var user: typedName !== "" ? ({ name: typedName, display: typedName })
        : (askingName || !users.length ? null : users[userIndex])

    // idle | auth | launching
    property string phase: "idle"
    property string message: ""
    property int failures: 0
    readonly property int motion: Theme.motion
    // Whose login it is, said for a moment after Up or Down chose another
    // person (a machine with more than one); otherwise nothing.
    property string chosen: ""
    // ADR 0074: the steps of the desktop's start this screen has seen, and
    // the progress line's length (it never shrinks).
    property var seen: ({})
    // When Return was pressed (ms since the epoch): handed to the session
    // (SIMURVAN_ENTER_AT), whose cover logs Enter to the desktop's first
    // complete frame (ADR 0074, the speed line).
    property real enterAt: 0
    property real progress: 0
    // ADR 0076: this screen's Hyprland kept the boot screen's frame (the bird
    // on the night) and draws nothing until this layer is mapped
    // (SIMURVAN_ADOPT_FRAME, set by bin/greeter): the screen is then whole
    // from its first frame, never faded in over the night in between.
    readonly property bool adopted: (Quickshell.env("SIMURVAN_ADOPT_FRAME") || "") !== ""
    // bin/greeter waits on this pipe for the first frame (ADR 0076).
    readonly property string wakePipe: (Quickshell.env("SIMURVAN_GREETER_STATE") || "/nonexistent") + "/wake"
    property bool said: false
    function sayDrawn() {
        if (said)
            return;
        said = true;
        wake.running = true;
        askKeyboard();
        readHour();
        userdb.running = true;
    }

    // ADR 0082: the bird takes the light of the hour, by this machine's
    // local clock, only once the first frame is on the screen (that frame
    // is the boot screen's saffron bird). Read again each minute while the
    // screen waits; with motion reduced read once, and fixed.
    property var light: null
    function readHour() {
        light = root.tint.tinted ? null : Z.hourLight(Z.minuteOf(new Date()));
    }

    // ADR 0358: the theme's accent, from root's tiny record, read once
    // before the first frame (AccentRecord.qml); untinted without one. A
    // tinted bird has no hour light.
    AccentRecord { id: accent }
    readonly property var marks: accent.marks
    readonly property var tint: marks.tint
    Timer {
        interval: 60000
        repeat: true
        running: root.said && root.motion > 0 && root.phase === "idle"
        onTriggered: root.readHour()
    }

    // ADR 0081: the field's hint under the line. This screen's Hyprland is
    // asked which layout its keyboard is on and whether Caps Lock is on,
    // once the first frame is on the screen (never in its way) and again
    // whenever the layout changes; the layout it started with is the
    // machine's first (ADR 0078).
    property string keymapBase: ""
    property string keymap: ""
    signal capsSeen(bool on)
    property bool askAgain: false
    function askKeyboard() {
        if (keyboardAsk.running)
            askAgain = true;
        else
            keyboardAsk.running = true;
    }
    Process {
        id: keyboardAsk
        command: ["hyprctl", "devices", "-j"]
        stdout: StdioCollector {
            onStreamFinished: {
                const k = Z.keyboard(text, root.keymapBase);
                root.keymapBase = k.base;
                root.keymap = k.other;
                if (k.caps !== null)
                    root.capsSeen(k.caps);
            }
        }
        onExited: if (root.askAgain) {
            root.askAgain = false;
            running = true;
        }
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "activelayout")
                root.askKeyboard();
        }
    }
    // ADR 0079: once this screen is up, it makes the desktop's cover's
    // first frame (CoverGrab.qml) where the desktop's shell reads it, from
    // invisible items, once per start; the person can type all the while.
    readonly property string coverDir: Quickshell.env("SIMURVAN_COVER_DIR") || H.coverDir
    property bool coverDone: false
    function keepCover(ok, parts, finals) {
        // Its maker goes once it has said (not inside its own signal).
        Qt.callLater(() => root.coverDone = true);
        if (!ok)
            return;
        // The cover first, the strip last (HandoffCover.qml looks for the
        // strip): on disk under its own name, a picture is whole.
        coverKeep.command = ["sh", "-c", "mv -f -- \"$1\" \"$2\" && mv -f -- \"$3\" \"$4\"", "sh", parts[0], finals[0], parts[1], finals[1]];
        coverKeep.running = true;
    }
    Process { id: coverKeep }
    function see(step) {
        const s = Object.assign({}, seen);
        s[step] = true;
        seen = s;
        progress = H.shown(progress, s);
    }

    signal rejected

    function choose(step) {
        if (users.length < 2 || phase !== "idle" || askingName || typedName !== "")
            return;
        const n = users.length;
        userIndex = (userIndex + step + n) % n;
        chosen = user.display;
        chosenTimer.restart();
    }
    Timer {
        id: chosenTimer
        interval: 2400
        onTriggered: root.chosen = ""
    }

    // The people again, from systemd's user database: the one chosen
    // stays chosen. Its list replaces /etc/passwd's only when it names
    // someone, so a userdbctl that fails or is missing changes nothing.
    function readUsers(text) {
        const found = People.parse(text);
        if (found.length === 0)
            return;
        const was = user && typedName === "" ? user.name : "";
        users = found;
        const i = found.findIndex(u => u.name === was);
        userIndex = i < 0 ? 0 : i;
    }

    // Ctrl+U: a username to type; again (with people listed), back to the
    // list. A name typed earlier is forgotten either way.
    function askName() {
        if (phase !== "idle")
            return;
        nameAsked = !(askingName && users.length > 0);
        typedName = "";
        message = "";
        chosen = "";
    }

    function login(password) {
        if (phase === "idle" && askingName) {
            // The username, given in: the field asks for its password,
            // and says whose for a moment.
            const name = People.typedName(password);
            if (name === "") {
                message = "Not a username";
                rejected();
                return;
            }
            typedName = name;
            message = "";
            chosen = name;
            chosenTimer.restart();
            return;
        }
        if (phase !== "idle" || !user)
            return;
        if (!Greetd.available) {
            message = "The login service is not running";
            rejected();
            return;
        }
        message = "";
        phase = "auth";
        enterAt = Date.now();
        conversation = Conversation.start(password);
        Greetd.createSession(user.name);
    }
    // This attempt's PAM conversation (Conversation.js): the password for
    // the first prompt, and what PAM said, for the screen.
    property var conversation: null

    // The login being checked given up, because greetd said nothing for
    // Conversation.silenceMs() (audit RX-UI-7). Never once greetd accepted
    // it (launching).
    function cancel(text) {
        if (phase !== "auth")
            return;
        Greetd.cancelSession();
        fail(text);
    }
    Timer {
        id: authWatch
        interval: Conversation.silenceMs()
        running: root.phase === "auth"
        onTriggered: root.cancel(Conversation.silent())
    }

    // Esc while greetd checks the password (ADR 0162): the person gives
    // the login up. Nothing was refused, so no ember and no
    // words: the field is open and empty again. Never once greetd accepted
    // it (launching).
    function giveUp() {
        if (phase !== "auth")
            return;
        Greetd.cancelSession();
        message = "";
        phase = "idle";
        conversation = null;
        seen = {};
        progress = 0;
    }

    function fail(text) {
        failures += 1;
        message = text;
        phase = "idle";
        conversation = null;
        seen = {};
        progress = 0;
        rejected();
    }

    Connections {
        target: Greetd

        function onAuthMessage(text, error, responseRequired, echoResponse) {
            if (root.phase !== "auth" || !root.conversation)
                return;
            authWatch.restart();
            const step = Conversation.message(root.conversation, text, error, responseRequired);
            if (step.respond !== undefined) {
                Greetd.respond(step.respond);
            } else if (step.cancel) {
                Greetd.cancelSession();
                root.fail(step.cancel);
            } else if (step.show) {
                root.message = step.show;
            }
        }
        function onAuthFailure(text) {
            if (root.phase !== "auth")
                return;
            root.fail(Conversation.failure(root.conversation));
        }
        function onError(text) {
            // Nothing in progress (a login this screen gave up already
            // says why): nothing to cancel or say.
            if (root.phase === "idle")
                return;
            Greetd.cancelSession();
            // greetd's own words, for whoever reads the journal
            // (simurvan-greeter-qs), never for the screen.
            console.warn("greetd error: " + text);
            root.fail(Conversation.greetdError());
        }
        function onReadyToLaunch() {
            root.phase = "launching";
            root.see("accepted");
            launchTimer.start();
        }
        // greetd took the session: this screen goes now (greetd wants the
        // greeter gone at once, and every millisecond here is the
        // person's).
        function onLaunched() {
            root.see("launched");
            leaveTimer.start();
        }
    }

    // greetd gets the session at once: the field becomes the line
    // (Hairline.qml) while greetd starts it, never a wait of its own (ADR
    // 0074: speed first). launch(..., false): Quickshell does not quit by itself,
    // so the window is still on the screen when this screen's Hyprland
    // ends (leaving, below), and its last frame is the bird and the line,
    // never this Hyprland's empty background.
    // greetd starts whatever command and environment the greeter names
    // here, after the password it was handed: the greeter is trusted
    // with the next login (ADR 0171).
    Timer {
        id: launchTimer
        interval: 1
        onTriggered: Greetd.launch(["/usr/share/simurvan/bin/session"], ["SIMURVAN_ENTER_AT=" + Math.round(root.enterAt)], false)
    }
    Timer {
        id: leaveTimer
        interval: 1
        onTriggered: leaving.running = true
    }
    // The login is done: `launched` tells greeter/hyprland.lua and
    // bin/greeter that Quickshell ending with its compositor is no
    // failure; then this Hyprland exits with the window mapped and leaves
    // its last frame on the screen (SIMURVAN_LEAVE_FRAME, packaging/hyprland).
    Process {
        id: leaving
        command: ["sh", "-c", "touch \"$SIMURVAN_GREETER_STATE/launched\"; exec hyprctl dispatch 'hl.dsp.exit()'"]
    }

    // Tests only (ADR 0036): with this file the greeter runs and shows
    // nothing, as on a GPU whose buffers Hyprland cannot show; its
    // watchdog (/usr/share/simurvan/bin/greeter) must then give tty1 to
    // the text login. Nothing creates it outside the ISO E2E test (an empty
    // file: `loaded`, not its text, says it is there). A binding, read
    // while the greeter's objects are made, before the Variants below make
    // a window (as the desktop shell's, shell.qml).
    readonly property bool drawNothing: {
        drawNothingFile.text();
        return drawNothingFile.loaded;
    }
    FileView {
        id: drawNothingFile
        path: "/etc/simurvan/e2e/greeter-draws-nothing"
        blockLoading: true
        printErrors: false
    }

    // One line into bin/greeter's pipe, opened for reading and writing so it
    // never blocks, and only when it is the pipe (a path that is anything
    // else is left alone).
    Process {
        id: wake
        command: ["sh", "-c", "[ -p \"$1\" ] && echo drawn 1<>\"$1\"", "sh", root.wakePipe]
    }

    FileView {
        path: "/etc/passwd"
        blockLoading: true
        onLoaded: root.users = People.parse(text())
    }
    Process {
        id: userdb
        command: ["userdbctl", "--output=classic", "--no-pager", "--no-legend", "user"]
        stdout: StdioCollector {
            onStreamFinished: root.readUsers(text)
        }
    }
    // Another screen than the laptop's own panel when one is on, then the
    // one at the top left (Screens.js, ADR 0160).
    readonly property var primaryScreen: Screens.primary(Quickshell.screens)

    Variants {
        model: root.drawNothing ? [] : Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            // The Simurgh and the keyboard are on one screen: primaryScreen.
            readonly property bool primary: modelData === root.primaryScreen

            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "simurvan-greeter"
            WlrLayershell.keyboardFocus: primary ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            // The window is transparent; its background is the face's below.
            // Under it is this Hyprland's background, the boot screen's night
            // that the console also shows (ADR 0040): the screen goes from the
            // boot screen to the login screen without a black frame.
            color: "transparent"

            // Its first frame swapped on the first screen: the login screen is
            // on the screen (bin/greeter is told at once, ADR 0076).
            Connections {
                target: face.Window.window
                ignoreUnknownSignals: true
                function onFrameSwapped() {
                    if (win.primary)
                        root.sayDrawn();
                }
            }

            // The whole login screen, its background with it, fades in once
            // over the night; at once when motion is reduced, and whole from
            // the first frame when the boot screen's frame was kept until it
            // (root.adopted).
            Item {
                id: face
                anchors.fill: parent
                opacity: root.adopted ? 1 : 0
                Component.onCompleted: opacity = 1
                Behavior on opacity { NumberAnimation { duration: root.motion * 4; easing.type: Easing.OutCubic } }

                readonly property var layout: Z.layout(width, height)

                // ADR 0079: the cover's pictures, made of invisible items
                // (never drawn here) once the first frame is on the screen.
                Loader {
                    active: win.primary && root.said && !root.coverDone
                    anchors.fill: parent
                    sourceComponent: CoverGrab {
                        dir: root.coverDir
                        screenWidth: win.modelData.width
                        screenHeight: win.modelData.height
                        ratio: Screen.devicePixelRatio
                        motion: root.motion
                        tint: root.tint
                        mark: root.marks.bird
                        giltMark: root.marks.gilt
                        onMade: (ok, parts, finals) => root.keepCover(ok, parts, finals)
                    }
                }

                // Zafaran night, the boot screen's (ADR 0070), on every screen.
                Rectangle {
                    anchors.fill: parent
                    color: Z.night
                }

                // The Simurgh and its field, on the first screen only.
                Simurgh {
                    id: bird
                    visible: win.primary
                    x: face.layout.x
                    y: face.layout.y
                    width: face.layout.width
                    height: face.layout.height
                    motion: root.motion
                    breathing: root.phase === "idle"
                    held: root.phase === "launching"
                    entrance: true
                    light: root.light
                    tint: root.tint
                    mark: root.marks.bird
                    giltMark: root.marks.gilt
                }

                Hairline {
                    id: field
                    visible: win.primary
                    anchors.fill: parent
                    layout: face.layout
                    tint: root.tint
                    motion: root.motion
                    phase: root.phase
                    progress: root.progress
                    focus: win.primary
                    open: root.phase === "idle" && (root.user !== null || root.askingName)
                    askingName: root.askingName
                    // Another person chosen (Up or Down): a password shown
                    // with Tab is hidden again (audit LOGIN-TAB).
                    person: root.user ? root.user.name : ""
                    keymap: root.keymap
                    words: root.chosen !== "" ? root.chosen
                        : root.message !== "" ? Z.failureWords(root.message)
                        : root.askingName ? People.nameWords(root.users.length) : ""
                    // ADR 0179: a key sends no light across the bird; its
                    // opening trace (ADR 0077) runs on while the password is
                    // typed, and only Return ends it.
                    onTyped: root.message = ""
                    onSubmitted: password => root.login(password)
                    onChooseUser: step => root.choose(step)
                    onAskName: root.askName()
                    onCancel: root.giveUp()
                    Connections {
                        target: root
                        function onRejected() {
                            field.wrong = true;
                            field.takeFocus();
                        }
                        function onCapsSeen(on) {
                            field.capsLock = on;
                        }
                    }
                }
            }
        }
    }
}
