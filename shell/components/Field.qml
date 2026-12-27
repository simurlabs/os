import QtQuick
import qs.services

// A one-line text field. `secret` hides the text (Ctrl+H shows it).
Rectangle {
    id: root
    property alias text: input.text
    property string placeholder: ""
    property bool secret: false
    property bool reveal: false
    // No box of its own, larger type: the menu's field (ADR 0188).
    property bool plain: false
    // Items that see each key first (the menu's Up/Down/Esc).
    property var forwardKeys: []
    // Room kept at the field's end, before the eye, for what its user puts
    // there (the polkit card's keyboard layout and reader): typed text
    // stops short of it (Greptile on #384).
    property real endInset: 0
    signal accepted
    readonly property alias input: input

    implicitHeight: 40
    radius: Theme.radiusSmall
    color: plain ? "transparent" : Theme.raised
    border.color: input.activeFocus ? Theme.accent : Theme.border
    border.width: plain ? 0 : (input.activeFocus ? 2 : 1)

    TextInput {
        id: input
        anchors.left: parent.left
        anchors.right: eye.left
        anchors.leftMargin: 12
        anchors.rightMargin: 8 + root.endInset
        anchors.verticalCenter: parent.verticalCenter
        color: Theme.text
        selectionColor: Theme.accentSoft
        selectedTextColor: Theme.text
        font.family: Theme.font
        font.pixelSize: root.plain ? 17 : 14
        Keys.forwardTo: root.forwardKeys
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
            Ui.key(event);
            if (root.secret && event.key === Qt.Key_H && (event.modifiers & Qt.ControlModifier)) {
                root.reveal = !root.reveal; event.accepted = true;
            }
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            visible: input.text === ""
            text: root.placeholder
            font.pixelSize: root.plain ? 17 : 14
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
