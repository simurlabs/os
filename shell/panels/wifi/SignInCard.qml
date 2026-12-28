import QtQuick
import qs.services
import qs.components

// ADR 0331: the network in use asks for a sign-in
// first. One calm card where the readings and tools would be (they mean
// nothing until the internet answers): what to do, where the page is, and
// one accent button. Enter on it opens the sign-in sheet.
Rectangle {
    id: root
    implicitHeight: 64
    radius: Theme.radiusSmall
    // The panel's soft glass (ADR 0297, 0298): the text's colour, faint,
    // edged a little brighter; a touch more under the pointer.
    // ADR 0346: chosen by the keys, the pointer's own glass and edge.
    color: (activeFocus && Ui.keysShown) || (hover.hovered && !Ui.keysShown) ? Theme.cursorFill : Qt.alpha(Theme.text, 0.045)
    border.width: 1
    border.color: (activeFocus && Ui.keysShown) || (hover.hovered && !Ui.keysShown) ? Theme.glassEdge : Qt.alpha(Theme.text, 0.12)
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: "Sign in to use the internet, " + Portal.place
    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            Portal.open();
            event.accepted = true;
        }
    }
    HoverHandler {
        id: hover
    }
    Rectangle {
        id: mark
        anchors.left: parent.left
        anchors.leftMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        width: 34
        height: 34
        radius: width / 2
        color: Qt.alpha(Theme.accent, 0.16)
        Icon {
            anchors.centerIn: parent
            name: "globe"
            size: 17
            color: Theme.accent
        }
    }
    Column {
        anchors.left: mark.right
        anchors.leftMargin: 12
        anchors.right: go.left
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        spacing: 2
        Label {
            width: parent.width
            text: "Sign in to use the internet"
            strong: true
        }
        Label {
            width: parent.width
            text: Portal.place
            small: true
            color: Theme.muted
        }
    }
    Button {
        id: go
        anchors.right: parent.right
        anchors.rightMargin: 14
        anchors.verticalCenter: parent.verticalCenter
        implicitHeight: 32
        primary: true
        text: "Sign in"
        onClicked: Portal.open()
    }
    MouseArea {
        anchors.fill: parent
        z: -1
        cursorShape: Qt.PointingHandCursor
        onClicked: Portal.open()
    }
}
