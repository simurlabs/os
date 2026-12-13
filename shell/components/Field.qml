import QtQuick
import qs.services

// A one-line text field. `secret` hides the text (Ctrl+H shows it).
Rectangle {
    id: root
    property alias text: input.text
    property string placeholder: ""
    property bool secret: false
    property bool reveal: false
    signal accepted
    readonly property alias input: input

    implicitHeight: 40
    radius: Theme.radiusControl
    color: Theme.raised
    border.color: input.activeFocus ? Theme.accent : Theme.border
    border.width: input.activeFocus ? 2 : 1

    TextInput {
        id: input
        anchors.left: parent.left
        anchors.right: eye.left
        anchors.leftMargin: 12
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        color: Theme.text
        selectionColor: Theme.accentSoft
        selectedTextColor: Theme.text
        font.family: Theme.font
        font.pixelSize: 14
        echoMode: root.secret && !root.reveal ? TextInput.Password : TextInput.Normal
        passwordCharacter: "•"
        activeFocusOnTab: true
        clip: true
        inputMethodHints: root.secret ? (Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhHiddenText) : Qt.ImhNone
        // For a screen reader (audit UI-6): named by its placeholder,
        // which is gone from the screen once something is typed.
        Accessible.role: Accessible.EditableText
        Accessible.name: root.placeholder
        Accessible.passwordEdit: echoMode === TextInput.Password
        onAccepted: root.accepted()
        Keys.onPressed: event => {
            if (root.secret && event.key === Qt.Key_H && (event.modifiers & Qt.ControlModifier)) {
                root.reveal = !root.reveal; event.accepted = true;
            }
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            visible: input.text === ""
            text: root.placeholder
            color: Theme.muted
        }
    }
    Item {
        id: eye
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        width: root.secret ? 24 : 0
        height: 24
        visible: root.secret
        Icon { anchors.centerIn: parent; name: "eye"; size: 18; color: root.reveal ? Theme.accent : Theme.muted }
        Accessible.role: Accessible.Button
        Accessible.name: root.reveal ? "Hide password" : "Show password"
        Accessible.onPressAction: root.reveal = !root.reveal
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.reveal = !root.reveal }
    }
}
