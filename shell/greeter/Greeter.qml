import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Greetd
import qs.services
import "Conversation.js" as Conversation
import "Zafaran.js" as Z

// Simurvan's login screen (ADR 0014, its look ADR 0072), started through
// shell/greeter.qml. greetd runs it as the user `greeter` inside a minimal
// Hyprland (/usr/share/simurvan/greeter/hyprland.lua).
// The boot screen carried on: the Simurgh alone on Zafaran night,
// breathing, and under it one field, the boot screen's passphrase field
// (Hairline.qml). The person is already chosen; only the password is
// typed. Nothing else is on the screen: no clock, no name, no list. A good
// password lets the bird's light rise and spread into the desktop's own
// background, and greetd starts the desktop
// (/usr/share/simurvan/bin/session). Other screens show only the night.
Scope {
    id: root

    // Who can log in: /etc/passwd, uid 1000-59999, with a real shell.
    property var users: []
    property int userIndex: 0
    readonly property var user: users.length ? users[userIndex] : null

    // idle | auth | launching
    property string phase: "idle"
    property string message: ""
    property int failures: 0
    readonly property int motion: Theme.motion
    // Whose login it is, said for a moment after Up or Down chose another
    // person (a machine with more than one); otherwise nothing.
    property string chosen: ""

    signal rejected

    function choose(step) {
        if (users.length < 2 || phase !== "idle")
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

    function parseUsers(text) {
        const out = [];
        for (const line of text.split("\n")) {
            const f = line.split(":");
            if (f.length < 7)
                continue;
            const uid = parseInt(f[2]);
            if (uid < 1000 || uid >= 60000)
                continue;
            if (/(nologin|false)$/.test(f[6]))
                continue;
            const gecos = (f[4] || "").split(",")[0];
            out.push({ name: f[0], display: gecos || f[0] });
        }
        users = out;
        userIndex = 0;
    }

    function login(password) {
        if (phase !== "idle" || !user)
            return;
        if (!Greetd.available) {
            message = "The login service is not running";
            rejected();
            return;
        }
        message = "";
        phase = "auth";
        conversation = Conversation.start(password);
        Greetd.createSession(user.name);
    }
    // This attempt's PAM conversation (Conversation.js): the password for
    // the first prompt, and what PAM said, for the screen.
    property var conversation: null

    function fail(text) {
        failures += 1;
        message = text;
        phase = "idle";
        conversation = null;
        rejected();
    }

    Connections {
        target: Greetd

        function onAuthMessage(text, error, responseRequired, echoResponse) {
            if (root.phase !== "auth" || !root.conversation)
                return;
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
            root.fail(text || "Could not log in");
        }
        function onReadyToLaunch() {
            root.phase = "launching";
            launchTimer.start();
        }
    }

    // The bird's light rises and spreads into the desktop's background
    // first, then greetd gets the session: it expects the greeter to quit
    // right after launch(). The last frame is that background, never black.
    Timer {
        id: launchTimer
        interval: Math.max(1, root.motion * 6)
        onTriggered: Greetd.launch(["/usr/share/simurvan/bin/session"])
    }

    // Tests only (ADR 0036): with this file the greeter runs and shows
    // nothing, as on a GPU whose buffers Hyprland cannot show; its
    // watchdog (/usr/share/simurvan/bin/greeter) must then give tty1 to
    // the text login. Nothing creates it outside the ISO E2E test. Read
    // before any window exists (Component.onCompleted): FileView's own read
    // is on a thread, and its answer can come after the window is shown.
    property bool drawNothing: false
    FileView {
        id: drawNothingFile
        path: "/etc/simurvan/e2e/greeter-draws-nothing"
        blockLoading: true
        printErrors: false
        onLoaded: root.drawNothing = true
    }
    Component.onCompleted: drawNothingFile.text()

    FileView {
        path: "/etc/passwd"
        blockLoading: true
        onLoaded: root.parseUsers(text())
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
        model: root.drawNothing ? [] : Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            // The Simurgh and the keyboard are on one screen: the one at the
            // top left of the layout (Hyprland puts the first monitor at
            // 0,0), whatever order the screens are listed in.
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

            // The whole login screen, its background with it, fades in once
            // over the night; at once when motion is reduced.
            Item {
                id: face
                anchors.fill: parent
                opacity: 0
                Component.onCompleted: opacity = 1
                Behavior on opacity { NumberAnimation { duration: root.motion * 4; easing.type: Easing.OutCubic } }

                readonly property var layout: Z.layout(width, height)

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
                    rising: root.phase === "launching"
                }

                Hairline {
                    id: field
                    visible: win.primary
                    anchors.fill: parent
                    layout: face.layout
                    motion: root.motion
                    phase: root.phase
                    focus: win.primary
                    open: root.phase === "idle" && root.user !== null
                    words: root.chosen !== "" ? root.chosen : Z.failureWords(root.message)
                    onTyped: {
                        bird.glint();
                        root.message = "";
                    }
                    onSubmitted: password => root.login(password)
                    onChooseUser: step => root.choose(step)
                    Connections {
                        target: root
                        function onRejected() {
                            field.wrong = true;
                            bird.shiver();
                            field.takeFocus();
                        }
                    }
                }

                // A good password: the bird's light spreads over every screen
                // into the desktop's background (the theme's base, the first
                // colour the desktop's Hyprland shows).
                Rectangle {
                    anchors.fill: parent
                    color: Theme.base
                    opacity: root.phase === "launching" ? 1 : 0
                    Behavior on opacity {
                        SequentialAnimation {
                            PauseAnimation { duration: root.motion * 2 }
                            NumberAnimation { duration: root.motion * 4; easing.type: Easing.InOutSine }
                        }
                    }
                }
            }
        }
    }
}
