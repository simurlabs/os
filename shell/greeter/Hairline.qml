import QtQuick
import "Zafaran.js" as Z

// The password field of the login screen (ADR 0072), the boot screen's
// passphrase field (simurvan.script) drawn again: no box, a saffron
// hairline under the Simurgh that grows from its centre as the password
// is typed, a small saffron feather for each character, the lock at the
// line's left end and the eye at its right. Tab (or the eye) shows the
// password in gilt and hides it again; Esc empties the field. A wrong password turns the line a
// soft ember until the next key. The real input is a TextInput no one
// sees; nothing it holds is drawn but by this item.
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
    property bool revealed: false
    // Words under the field: what PAM said, or whose login this is when
    // Up or Down chose another person.
    property string words: ""

    readonly property alias text: input.text
    readonly property int count: input.length

    signal submitted(string password)
    signal typed
    signal chooseUser(int step)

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
        echoMode: field.revealed ? TextInput.Normal : TextInput.Password
        passwordMaskDelay: 0
        cursorVisible: false
        cursorDelegate: Item {}
        selectByMouse: false
        clip: true
        color: Z.gilt
        selectionColor: "transparent"
        selectedTextColor: Z.gilt
        opacity: field.revealed ? 1 : 0
        font.family: "Inter"
        font.pixelSize: Math.max(13, Math.round(field.layout.featherH * 0.95))
        font.letterSpacing: 1.5
        inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhHiddenText | Qt.ImhNoAutoUppercase
        property int was: 0
        onTextChanged: {
            if (length > was)
                field.typed();
            was = length;
            // One feather more or fewer, never all of them made again: a
            // key costs one small image, so typing never waits on drawing.
            const want = Z.featherCount(length);
            while (plumes.count < want)
                plumes.append({});
            while (plumes.count > want)
                plumes.remove(plumes.count - 1);
            if (length > 0)
                field.wrong = false;
        }
        onAccepted: {
            if (text === "")
                return;
            const p = text;
            text = "";
            field.submitted(p);
        }
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                field.revealed = !field.revealed;
                event.accepted = true;
            } else if (event.key === Qt.Key_Escape) {
                text = "";
                event.accepted = true;
            } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
                field.chooseUser(event.key === Qt.Key_Down ? 1 : -1);
                event.accepted = true;
            }
        }
    }

    // The feathers, centred over the line; each comes in with a small fall.
    Row {
        id: feathers
        visible: !field.revealed
        x: Math.round(field.width / 2 - width / 2)
        y: field.layout.featherY
        spacing: field.layout.featherStep - field.layout.featherW
        Behavior on x { enabled: !field.still; NumberAnimation { duration: 110; easing.type: Easing.OutCubic } }
        Repeater {
            model: ListModel { id: plumes }
            Image {
                source: "art/feather.png"
                width: field.layout.featherW
                height: field.layout.featherH
                smooth: true
                mipmap: true
                opacity: 0
                property real fall: field.still ? 0 : -field.layout.featherH * 0.25
                Component.onCompleted: {
                    opacity = 1;
                    fall = 0;
                }
                Behavior on opacity { enabled: !field.still; NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }
                Behavior on fall { enabled: !field.still; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                y: fall
            }
        }
    }

    // The hairline: saffron, or ember after a wrong password, crossfaded.
    Item {
        id: line
        readonly property real full: Z.lineWidth(field.layout, field.count)
        width: full
        height: 1
        x: Math.round(field.width / 2 - width / 2)
        y: field.layout.lineY
        Behavior on width { enabled: !field.still; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
        // At rest it breathes with the bird, softly; while greetd checks,
        // two motes of light run from its centre to its ends.
        property real breath: 1
        SequentialAnimation on breath {
            running: !field.still && field.phase === "idle" && field.count === 0
            loops: Animation.Infinite
            onRunningChanged: if (!running) line.breath = 1
            NumberAnimation { from: 1; to: 0.7; duration: 2000; easing.type: Easing.InOutSine }
            NumberAnimation { from: 0.7; to: 1; duration: 2000; easing.type: Easing.InOutSine }
        }
        opacity: field.phase === "launching" ? 0 : breath
        Behavior on opacity { enabled: !field.still && field.phase === "launching"; NumberAnimation { duration: field.motion * 2 } }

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
        Repeater {
            model: field.phase === "auth" && !field.still ? [-1, 1] : []
            Image {
                required property int modelData
                source: "art/mote.png"
                width: field.layout.featherW
                height: width
                property real run: 0
                x: line.width / 2 - width / 2 + modelData * run * line.width / 2
                y: -height / 2
                opacity: Math.sin(run * Math.PI)
                NumberAnimation on run {
                    from: 0
                    to: 1
                    duration: 900
                    loops: Animation.Infinite
                    easing.type: Easing.InOutSine
                }
            }
        }
    }

    // The lock and the eye, at the ends of the longest line.
    Image {
        source: "art/lock.png"
        x: field.layout.lockX
        y: field.layout.iconY
        width: field.layout.icon
        height: width
        smooth: true
        mipmap: true
        opacity: field.phase === "launching" ? 0 : 0.9
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
    }
    Image {
        source: field.revealed ? "art/eye-off.png" : "art/eye.png"
        x: field.layout.eyeX
        y: field.layout.iconY
        width: field.layout.icon
        height: width
        smooth: true
        mipmap: true
        opacity: field.phase === "launching" ? 0 : 0.9
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
        MouseArea {
            anchors.fill: parent
            anchors.margins: -8
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                field.revealed = !field.revealed;
                input.forceActiveFocus();
            }
        }
    }

    // A few words under the line, only when there is something to say.
    Text {
        x: field.width / 2 - width / 2
        y: field.layout.lineY + field.layout.gap
        width: Math.min(field.width * 0.8, implicitWidth)
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        text: field.words
        color: Z.parchment
        font.family: "Inter"
        font.pixelSize: Math.max(13, Math.round(field.layout.icon * 0.85))
        opacity: field.words !== "" && field.phase !== "launching" ? 1 : 0
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
    }
}
