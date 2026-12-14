import QtQuick
import "Zafaran.js" as Z
import "Handoff.js" as H

// The password field of the login screen (ADR 0072), its feathers a wing
// since ADR 0081: no box, a saffron hairline under the Simurgh and over it
// a wing of Z.wing small saffron feathers fanned along a curve that rises
// to its tips, as the bird's wings do. Typing lights Z.wingLit of them in
// a pattern that turns at every key and opens the line to one length, so
// how long the password is cannot be read off the screen; each key sends a
// soft saffron glint from the line's centre to its ends. The Simurgh and
// one quiet field, nothing to look at or click beside it (ADR 0072,
// 2026-12-10: no lock, no eye). Tab turns the feathers into the password
// in gilt and hides it again, for this attempt only: Return, a wrong
// password and another person chosen hide it again at once, so the next
// attempt and the next person never start with it on the screen (audit
// LOGIN-TAB), and 15 s without a key does too (audit UI-9). Esc empties
// the field, and while greetd checks a password gives that login up
// (cancel, ADR 0162). A wrong password sheds the lit feathers: they loosen, drift a
// few pixels, turn ember and fade, and the line stays a soft ember until
// the next key; "Wrong password" is said under it (words, audit UI-6).
// Caps Lock, or another keyboard layout than the machine's
// first, is said in a tiny gilt word under the line, only then. The real input is a TextInput no one sees;
// nothing it holds is drawn but by this item.
//
// A username (audit UI-5): while Greeter.qml asks for one (askingName: no
// one is listed, or Ctrl+U), the same input takes it, drawn as typed in
// gilt where the password shows with Tab, the wing at rest; Return gives
// it in (submitted) and the field asks for the password. Ctrl+U asks for
// a username at any time (askName).
//
// From Return on the field becomes the progress line in place (ADR
// 0074): the feathers fade, the hairline draws in to
// the track (its length at rest) and fills from its left end with
// `progress`, what has really happened of the desktop's start
// (Handoff.js). The desktop's cover draws the same track at the same place
// (shell/greeter/HandoffCover.qml) and carries it on.
//
// It fills the screen and draws where Zafaran.layout says, so the field
// is exactly where the boot screen asked for the passphrase. A focus scope:
// the window gives it the keyboard, and it gives it to the input.
FocusScope {
    id: field

    required property var layout
    property int motion: 160
    readonly property bool still: motion === 0
    // idle | auth | launching (Greeter.qml)
    property string phase: "idle"
    // Whether a password can be typed now (not while greetd checks one).
    property bool open: true
    property bool wrong: false
    // Tab: the password shown in gilt. Never outlives the attempt it was
    // asked for (audit LOGIN-TAB): hidden again on Return (onAccepted),
    // when the password was refused (wrong) and when another person is
    // chosen (person). Nor the person at the keyboard (audit UI-9): with no
    // key for revealIdle ms it is hidden again, the password still typed.
    property bool revealed: false
    // 15 s: a pause to read the password back or think is far shorter, and
    // the screen never holds it for anyone who walked away; the time the
    // desktop takes to dim (hypridle, 240 s) is a screen's, not a password's.
    property int revealIdle: 15000
    onWrongChanged: if (wrong) revealed = false
    // Whose password this is (Greeter.qml: the chosen user's name).
    property string person: ""
    onPersonChanged: revealed = false
    // A username is typed, not a password (Greeter.qml, audit UI-5): shown
    // as typed; Tab and Up/Down do nothing. Whatever was typed for one is
    // never kept for the other.
    property bool askingName: false
    onAskingNameChanged: {
        revealed = false;
        input.text = "";
        input.opacity = askingName ? 1 : 0;
    }
    // Words under the field: what PAM said, or whose login this is when
    // Up or Down chose another person.
    property string words: ""
    // 0 to 1 once launching (Handoff.progress).
    property real progress: 0
    // From Return on (greetd checking, then starting the desktop) the field
    // is the line, so the morph is done by the time the password is
    // accepted and costs the login nothing; a wrong password brings the
    // field back.
    readonly property bool going: phase === "auth" || phase === "launching"

    readonly property alias text: input.text
    readonly property int count: input.length

    // ADR 0081: the wing. Its places on this screen, made once per size.
    readonly property var places: Z.wingPlaces(layout)
    // Each attempt's pattern starts somewhere else (seed) and turns at
    // every key (step), so neither says how many characters were typed.
    property int seed: Math.floor(Math.random() * Z.wing)
    property int step: 0
    readonly property var lit: count > 0 ? Z.wingLight(seed, step) : Z.wingDark()
    // The feathers lit when the password was given in: what a wrong one
    // sheds.
    property var shed: Z.wingDark()
    // Caps Lock, as the keys typed say it (and Greeter.qml from Hyprland).
    property bool capsLock: false
    // Another keyboard layout than the machine's first, by its name; ""
    // when it is the first (Greeter.qml, from Hyprland).
    property string keymap: ""
    // Tab: the feathers become the password in gilt in Z.revealMs; it is
    // hidden again at once (audit LOGIN-TAB).
    onRevealedChanged: {
        if (revealed)
            revealWatch.restart();
        else
            revealWatch.stop();
        letters.stop();
        if (revealed && !still)
            letters.start();
        else
            input.opacity = revealed || askingName ? 1 : 0;
    }
    NumberAnimation {
        id: letters
        target: input
        property: "opacity"
        from: 0
        to: 1
        duration: Z.revealMs
        easing.type: Easing.OutCubic
    }

    // Nobody at the keyboard while the password is shown: hidden, at once
    // (onRevealedChanged), with motion reduced too. Every key counts again.
    Timer {
        id: revealWatch
        interval: field.revealIdle
        onTriggered: field.revealed = false
    }

    signal submitted(string password)
    signal typed
    signal chooseUser(int step)
    // Ctrl+U: a username to type (Greeter.qml's askName).
    signal askName
    // Esc while greetd checks the password (ADR 0162): give that login up
    // (Greeter.qml's giveUp). The input takes no keys then (open is
    // false), so the field itself hears it.
    signal cancel

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Escape && field.phase === "auth") {
            field.cancel();
            event.accepted = true;
        }
    }

    function clear() {
        input.text = "";
    }
    function takeFocus() {
        input.forceActiveFocus();
    }

    TextInput {
        id: input
        // Under the feathers, where a reader looks for it; drawn only when
        // the password is shown.
        x: field.width / 2 - width / 2
        y: field.layout.featherY + field.layout.featherH - height
        width: field.layout.lineMax
        horizontalAlignment: TextInput.AlignHCenter
        focus: true
        enabled: field.open
        echoMode: field.revealed || field.askingName ? TextInput.Normal : TextInput.Password
        passwordMaskDelay: 0
        cursorVisible: false
        cursorDelegate: Item {}
        selectByMouse: false
        clip: true
        color: Z.gilt
        selectionColor: "transparent"
        selectedTextColor: Z.gilt
        // Shown only through onRevealedChanged: in over Z.revealMs, out at once.
        opacity: 0
        font.family: "Inter"
        font.pixelSize: Math.max(13, Math.round(field.layout.featherH * 0.95))
        font.letterSpacing: 1.5
        inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhHiddenText | Qt.ImhNoAutoUppercase
        // For a screen reader (audit UI-6): a password edit while hidden
        // (Qt then gives no name; its role and state say "password"),
        // named for what it asks when shown or asking for a username; its
        // description is the words under the line ("Wrong password").
        Accessible.role: Accessible.EditableText
        Accessible.name: field.askingName ? "Username" : field.person !== "" ? "Password for " + field.person : "Password"
        Accessible.passwordEdit: echoMode === TextInput.Password
        Accessible.description: field.words
        property int was: 0
        onTextChanged: {
            if (length > was)
                field.typed();
            // Every key turns the wing's pattern and sends one glint: the
            // feathers are all there already, so a key never makes an image
            // and typing never waits on drawing.
            if (length !== was) {
                field.step += 1;
                glint.send();
            }
            was = length;
            if (length > 0)
                field.wrong = false;
        }
        onAccepted: {
            // Given in (or nothing to give): what the next attempt types is
            // hidden until Tab is pressed again.
            field.revealed = false;
            if (text === "")
                return;
            const p = text;
            field.shed = field.lit;
            text = "";
            // The next attempt's pattern starts somewhere new.
            field.seed = Math.floor(Math.random() * Z.wing);
            field.step = 0;
            field.submitted(p);
        }
        Keys.onPressed: event => {
            // Someone is there: a password shown stays shown (audit UI-9).
            if (field.revealed)
                revealWatch.restart();
            // Caps Lock: its key turns it; a letter says how it is.
            if (event.key === Qt.Key_CapsLock) {
                field.capsLock = !field.capsLock;
            } else {
                const caps = Z.capsFrom(event.text, (event.modifiers & Qt.ShiftModifier) !== 0);
                if (caps !== null)
                    field.capsLock = caps;
            }
            if (event.key === Qt.Key_U && (event.modifiers & Qt.ControlModifier)) {
                field.askName();
                event.accepted = true;
            } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                if (!field.askingName)
                    field.revealed = !field.revealed;
                event.accepted = true;
            } else if (event.key === Qt.Key_Escape) {
                text = "";
                event.accepted = true;
            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                if (!field.askingName)
                    field.chooseUser(event.key === Qt.Key_Down ? 1 : -1);
                event.accepted = true;
            }
        }
    }

    // The wing, centred over the line: every feather always there, each lit
    // or at rest. It goes with the field from Return on (ADR 0074), and
    // gives way to the password in gilt while Tab shows it.
    Item {
        id: wingItem
        objectName: "wing"
        anchors.fill: parent
        opacity: field.going ? 0 : 1
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion; easing.type: Easing.OutCubic } }
        Item {
            id: plumage
            objectName: "plumage"
            anchors.fill: parent
            opacity: field.revealed || field.askingName ? 0 : 1
            Behavior on opacity { enabled: !field.still; NumberAnimation { duration: Z.revealMs; easing.type: Easing.OutCubic } }
            Repeater {
                model: field.places
                Image {
                    required property var modelData
                    required property int index
                    source: "art/feather.png"
                    width: Math.round(field.layout.featherW * modelData.size)
                    height: Math.round(field.layout.featherH * modelData.size)
                    x: Math.round(field.width / 2 + modelData.x - width / 2)
                    y: field.layout.featherY + field.layout.featherH - height - modelData.lift
                    transformOrigin: Item.Bottom
                    rotation: modelData.turn
                    mirror: modelData.mirror
                    smooth: true
                    mipmap: true
                    opacity: field.lit[index] ? 1 : Z.wingRest
                    Behavior on opacity { enabled: !field.still; NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                }
            }
        }
    }

    // A wrong password: the feathers it lit loosen, drift a few pixels out
    // and down, turn ember and fade (loosen 0 to 1). With motion reduced
    // they stay, still and ember, until the next key.
    Item {
        id: ember
        objectName: "ember"
        anchors.fill: parent
        property real loosen: 1
        visible: loosen < 1
        readonly property real drift: Math.max(2, Math.round(field.layout.featherH * 0.22))
        Connections {
            target: field
            function onWrongChanged() {
                loosenRun.stop();
                if (field.wrong && !field.still)
                    loosenRun.start();
                else
                    ember.loosen = field.wrong ? 0 : 1;
            }
        }
        NumberAnimation {
            id: loosenRun
            target: ember
            property: "loosen"
            from: 0
            to: 1
            duration: field.motion * 4.5
            easing.type: Easing.InQuad
        }
        Repeater {
            model: field.places
            Image {
                required property var modelData
                required property int index
                readonly property real out: modelData.x === 0 ? 0 : (modelData.x > 0 ? 1 : -1)
                source: "art/feather-ember.png"
                visible: field.shed[index] === true
                width: Math.round(field.layout.featherW * modelData.size)
                height: Math.round(field.layout.featherH * modelData.size)
                x: Math.round(field.width / 2 + modelData.x - width / 2 + out * ember.drift * ember.loosen)
                y: field.layout.featherY + field.layout.featherH - height - modelData.lift + ember.drift * ember.loosen
                transformOrigin: Item.Bottom
                rotation: modelData.turn + out * 8 * ember.loosen
                mirror: modelData.mirror
                smooth: true
                mipmap: true
                opacity: 1 - ember.loosen
            }
        }
    }

    // The hairline: saffron, or ember after a wrong password, crossfaded.
    Item {
        id: line
        objectName: "line"
        readonly property real full: field.going ? H.trackWidth(field.layout) : Z.lineWidth(field.layout, field.count)
        width: full
        height: 1
        x: Math.round(field.width / 2 - width / 2)
        y: field.layout.lineY
        Behavior on width { enabled: !field.still; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
        // At rest it breathes with the bird, softly.
        property real breath: 1
        SequentialAnimation on breath {
            running: !field.still && field.phase === "idle" && field.count === 0
            loops: Animation.Infinite
            onRunningChanged: if (!running) line.breath = 1
            NumberAnimation { from: 1; to: 0.7; duration: 2000; easing.type: Easing.InOutSine }
            NumberAnimation { from: 0.7; to: 1; duration: 2000; easing.type: Easing.InOutSine }
        }
        // The track: the hairline, dimmed, under the fill.
        opacity: field.going ? 0.3 : breath
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion } }

        Image {
            anchors.fill: parent
            source: "art/line.png"
            smooth: true
            opacity: field.wrong ? 0 : 1
            Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
        }
        Image {
            anchors.fill: parent
            source: "art/line-ember.png"
            smooth: true
            opacity: field.wrong ? 1 : 0
            Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
        }
    }

    // The glint a key sends (ADR 0081): one small saffron image over the
    // line, its two points of light running from the centre to the ends as
    // it widens, fading as they go. A key during a glint starts it again.
    Image {
        id: glint
        objectName: "glint"
        source: "art/glint.png"
        smooth: true
        property real run: 1
        visible: run < 1 && !field.going
        width: Math.max(1, Math.round(line.width * (0.12 + 0.88 * run)))
        height: Math.max(3, Math.round(field.layout.featherH * 0.45))
        x: Math.round(field.width / 2 - width / 2)
        y: Math.round(field.layout.lineY + 0.5 - height / 2)
        opacity: 1 - run * run
        function send() {
            glintRun.stop();
            if (!field.still)
                glintRun.start();
        }
        NumberAnimation {
            id: glintRun
            target: glint
            property: "run"
            from: 0
            to: 1
            duration: field.motion * 2.6
            easing.type: Easing.OutCubic
        }
    }

    // The fill: the hairline at full strength from the track's left end, as
    // long as what has happened (never shorter than it was).
    Item {
        id: fill
        visible: field.going
        x: line.x
        y: field.layout.lineY
        height: 1
        width: Math.round(line.width * field.progress)
        clip: true
        Behavior on width { enabled: !field.still; NumberAnimation { duration: H.fillDuration(field.motion); easing.type: Easing.OutCubic } }
        Image {
            width: line.width
            height: 1
            source: "art/line.png"
            smooth: true
        }
    }

    // Caps Lock, or another layout than the machine's first (ADR 0081): a
    // tiny gilt word under the line, only while it is so.
    Text {
        id: hint
        objectName: "hint"
        readonly property string says: Z.hint(field.capsLock, field.keymap)
        x: Math.round(field.width / 2 - width / 2)
        y: field.layout.lineY + Math.max(3, Math.round(field.layout.gap * 0.3))
        text: says
        // A layout's name is the system's words, not this screen's markup
        // (audit UI-8).
        textFormat: Text.PlainText
        color: Z.gilt
        font.family: "Inter"
        font.pixelSize: Math.max(10, Math.round(field.layout.featherH * 0.6))
        font.letterSpacing: 1
        opacity: says !== "" && !field.going ? 0.85 : 0
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion } }
    }

    // A few words under the line, only when there is something to say.
    // They are PAM's, or a person's full name from /etc/passwd: drawn as the
    // characters they are, never read as markup, so no name or message can
    // lay out a picture, a table or a fake notice on the login screen
    // (audit UI-8).
    Text {
        x: field.width / 2 - width / 2
        y: field.layout.lineY + field.layout.gap + (hint.says !== "" ? hint.height : 0)
        width: Math.min(field.width * 0.8, implicitWidth)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: field.words
        textFormat: Text.PlainText
        color: Z.parchment
        font.family: "Inter"
        font.pixelSize: Math.max(13, Math.round(field.layout.icon * 0.85))
        opacity: field.words !== "" && !field.going ? 1 : 0
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
    }
}
