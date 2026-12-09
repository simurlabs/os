import QtQuick
import "Zafaran.js" as Z
import "Handoff.js" as H

// The password field of the login screen (ADR 0072), the boot screen's
// passphrase field (simurvan.script) drawn again: no box, a saffron
// hairline under the Simurgh that grows from its centre as the password
// is typed, a small saffron feather for each character, the lock at the
// line's left end and the eye at its right. Tab (or the eye) shows the
// password in gilt and hides it again; Esc empties the field. A wrong password turns the line a
// soft ember until the next key. The real input is a TextInput no one
// sees; nothing it holds is drawn but by this item.
//
// From Return on the field becomes the progress line in place (ADR
// 0074): the feathers, the lock and the eye fade, the hairline draws in to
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
    property bool revealed: false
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
        opacity: field.going ? 0 : 1
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion; easing.type: Easing.OutCubic } }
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

    // The lock and the eye, at the ends of the longest line.
    Image {
        source: "art/lock.png"
        x: field.layout.lockX
        y: field.layout.iconY
        width: field.layout.icon
        height: width
        smooth: true
        mipmap: true
        opacity: field.going ? 0 : 0.9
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
        opacity: field.going ? 0 : 0.9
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
        opacity: field.words !== "" && !field.going ? 1 : 0
        Behavior on opacity { enabled: !field.still; NumberAnimation { duration: field.motion * 2 } }
    }
}
