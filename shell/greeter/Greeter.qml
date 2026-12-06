import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Services.Greetd
import qs.services
import qs.components
import "Conversation.js" as Conversation

// Simurvan's login screen (ADR 0014), started through shell/greeter.qml.
// greetd runs it as the user `greeter` inside a minimal Hyprland
// (/usr/share/simurvan/greeter/hyprland.lua).
// Two slow lights drift behind the name, set in Libron, and the time of
// the machine's region; the password goes in one pill. A good password
// lets the lights open and greetd starts the desktop
// (/usr/share/simurvan/bin/session).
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
    property string hostname: "simurvan"
    readonly property int motion: Theme.motion

    // The machine's own time: its time zone (/etc/localtime, chosen in the
    // installer) and its locale's way of writing it (12 or 24 hours).
    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }
    readonly property string time: Qt.formatTime(clock.date, Qt.locale().timeFormat(Locale.ShortFormat))

    signal rejected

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

    // The lattice opens first, then greetd gets the session: it expects the
    // greeter to quit right after launch().
    Timer {
        id: launchTimer
        interval: Math.max(1, root.motion * 2)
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
    FileView {
        path: "/etc/hostname"
        blockLoading: true
        printErrors: false
        onLoaded: {
            const h = text().trim();
            if (h)
                root.hostname = h;
        }
    }

    Process { id: poweroff; command: ["systemctl", "poweroff"] }
    Process { id: reboot; command: ["systemctl", "reboot"] }

    Variants {
        model: root.drawNothing ? [] : Quickshell.screens

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData
            readonly property bool primary: modelData === Quickshell.screens[0]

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

                Rectangle {
                    anchors.fill: parent
                    color: Theme.base
                }

                // Two soft lights, the theme's accent and turquoise, drifting
                // slowly; they only move, so any GPU (or none) keeps up.
                Item {
                    id: backdrop
                    anchors.fill: parent
                    opacity: 0
                    Component.onCompleted: opacity = 1
                    Behavior on opacity { NumberAnimation { duration: root.motion * 5; easing.type: Easing.OutCubic } }
                    states: State {
                        when: root.phase === "launching"
                        PropertyChanges { backdrop.scale: 1.25; backdrop.opacity: 0 }
                    }
                    transitions: Transition {
                        NumberAnimation { properties: "scale,opacity"; duration: root.motion * 2; easing.type: Easing.InCubic }
                    }

                    Light {
                        tint: Theme.accent
                        size: Math.max(win.width, win.height) * 0.9
                        cx: win.width * 0.32
                        cy: win.height * 0.38
                        drift: win.width * 0.06
                        period: root.motion > 0 ? 26000 : 0
                    }
                    Light {
                        tint: Theme.turquoise
                        size: Math.max(win.width, win.height) * 0.8
                        cx: win.width * 0.70
                        cy: win.height * 0.66
                        drift: win.width * 0.05
                        period: root.motion > 0 ? 31000 : 0
                        phase: 0.5
                    }
                }

                Item {
                    id: content
                    anchors.fill: parent
                    opacity: root.phase === "launching" ? 0 : 1
                    Behavior on opacity { NumberAnimation { duration: root.motion * 2 } }

                    Column {
                        anchors.centerIn: parent
                        anchors.verticalCenterOffset: -parent.height * 0.04
                        spacing: 0

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Simurvan"
                            color: Theme.text
                            font.family: "Libron H"
                            font.pixelSize: Math.round(Math.min(win.width, 1920) / 17)
                            font.letterSpacing: 1
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            topPadding: 4
                            text: root.time
                            color: Theme.subtext
                            font.family: Theme.font
                            font.pixelSize: Math.round(Math.min(win.width, 1920) / 40)
                            font.weight: Font.Light
                            font.letterSpacing: 2
                            font.features: { "tnum": 1 }
                        }

                        Item { width: 1; height: 64 }

                        // Avatar: the initial in a ring that turns while checking.
                        Item {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 96
                            height: 96
                            Rectangle {
                                id: ring
                                anchors.fill: parent
                                radius: width / 2
                                color: "transparent"
                                border.width: 2
                                border.color: root.phase === "auth" ? Theme.turquoise : Theme.accent
                                opacity: 0.9
                                Behavior on border.color { ColorAnimation { duration: root.motion } }
                            }
                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: 6
                                radius: width / 2
                                color: Theme.accentSoft
                                Text {
                                    anchors.centerIn: parent
                                    text: root.user ? root.user.display.charAt(0).toUpperCase() : ""
                                    color: Theme.accent
                                    font.family: Theme.font
                                    font.pixelSize: 36
                                    font.weight: Font.DemiBold
                                }
                            }
                            // A short arc that circles while greetd checks.
                            Rectangle {
                                width: 10
                                height: 10
                                radius: 5
                                color: Theme.turquoise
                                visible: root.phase === "auth"
                                x: parent.width / 2 - 5 + Math.cos(spin.angle) * (parent.width / 2 - 1)
                                y: parent.height / 2 - 5 + Math.sin(spin.angle) * (parent.height / 2 - 1)
                            }
                            QtObject {
                                id: spin
                                property real angle: -Math.PI / 2
                                NumberAnimation on angle {
                                    running: root.phase === "auth"
                                    from: -Math.PI / 2
                                    to: Math.PI * 1.5
                                    duration: 900
                                    loops: Animation.Infinite
                                }
                            }
                        }

                        Item { width: 1; height: 16 }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: root.user ? root.user.display : "No user to log in"
                            color: Theme.text
                            font.family: Theme.font
                            font.pixelSize: 22
                            font.weight: Font.DemiBold
                        }
                        Row {
                            anchors.horizontalCenter: parent.horizontalCenter
                            spacing: 6
                            topPadding: 8
                            visible: root.users.length > 1
                            Repeater {
                                model: root.users.length
                                Rectangle {
                                    required property int index
                                    width: index === root.userIndex ? 16 : 6
                                    height: 6
                                    radius: 3
                                    color: index === root.userIndex ? Theme.accent : Theme.muted
                                    Behavior on width { NumberAnimation { duration: root.motion } }
                                }
                            }
                        }

                        Item { width: 1; height: 24 }

                        // The password pill.
                        Item {
                            id: pillBox
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 340
                            height: 52

                            Rectangle {
                                id: pill
                                width: parent.width
                                height: parent.height
                                radius: height / 2
                                color: Theme.surface
                                border.width: password.activeFocus ? 2 : 1
                                border.color: root.message !== "" ? Theme.danger : (password.activeFocus ? Theme.accent : Theme.border)
                                Behavior on border.color { ColorAnimation { duration: root.motion } }

                                TextInput {
                                    id: password
                                    anchors.left: parent.left
                                    anchors.right: go.left
                                    anchors.leftMargin: 22
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    focus: win.primary
                                    enabled: root.phase === "idle" && root.user !== null
                                    echoMode: TextInput.Password
                                    passwordCharacter: "●"
                                    passwordMaskDelay: 0
                                    color: Theme.text
                                    font.family: Theme.font
                                    font.pixelSize: 16
                                    font.letterSpacing: 3
                                    clip: true
                                    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhHiddenText
                                    onTextChanged: if (text !== "") root.message = ""
                                    onAccepted: {
                                        const p = text;
                                        text = "";
                                        root.login(p);
                                    }
                                    Keys.onPressed: event => {
                                        if (root.users.length > 1 && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                                            const n = root.users.length;
                                            root.userIndex = (root.userIndex + (event.key === Qt.Key_Down ? 1 : n - 1)) % n;
                                            event.accepted = true;
                                        }
                                    }
                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: password.text === ""
                                        text: root.phase === "auth" ? "Checking…" : "Password"
                                        color: Theme.muted
                                        font.family: Theme.font
                                        font.pixelSize: 16
                                    }
                                }

                                Rectangle {
                                    id: go
                                    anchors.right: parent.right
                                    anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 40
                                    height: 40
                                    radius: 20
                                    color: password.text !== "" ? Theme.accent : Theme.raised
                                    Behavior on color { ColorAnimation { duration: root.motion } }
                                    Glyph {
                                        anchors.centerIn: parent
                                        name: "chevron-right"
                                        size: 20
                                        color: password.text !== "" ? Theme.accentInk : Theme.muted
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: password.accepted()
                                    }
                                }
                            }

                            // A wrong password shakes the pill, once.
                            SequentialAnimation {
                                id: shake
                                NumberAnimation { target: pill; property: "x"; to: -12; duration: 50 }
                                NumberAnimation { target: pill; property: "x"; to: 10; duration: 60 }
                                NumberAnimation { target: pill; property: "x"; to: -6; duration: 60 }
                                NumberAnimation { target: pill; property: "x"; to: 0; duration: 50 }
                            }
                            Connections {
                                target: root
                                function onRejected() {
                                    if (root.motion > 0)
                                        shake.restart();
                                    password.forceActiveFocus();
                                }
                            }
                        }

                        Item { width: 1; height: 14 }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            height: 20
                            text: root.message
                            color: Theme.danger
                            font.family: Theme.font
                            font.pixelSize: 14
                            opacity: root.message !== "" ? 1 : 0
                            Behavior on opacity { NumberAnimation { duration: root.motion } }
                        }
                    }

                    // The machine's name, bottom left; power and restart, bottom right.
                    Text {
                        anchors.left: parent.left
                        anchors.bottom: parent.bottom
                        anchors.margins: 28
                        text: root.hostname
                        color: Theme.muted
                        font.family: Theme.fontMono
                        font.pixelSize: 13
                    }
                    Row {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 20
                        spacing: 8
                        Repeater {
                            model: [
                                { icon: "rotate", run: () => reboot.running = true },
                                { icon: "power", run: () => poweroff.running = true }
                            ]
                            Rectangle {
                                required property var modelData
                                width: 40
                                height: 40
                                radius: 20
                                color: hover.containsMouse ? Theme.raised : "transparent"
                                Glyph { anchors.centerIn: parent; name: modelData.icon; size: 18; color: Theme.subtext }
                                MouseArea {
                                    id: hover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: modelData.run()
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
