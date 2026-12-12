import QtQuick
import qs.services

// Back arrow, title and an optional control on the right.
Item {
    id: root
    property string title: ""
    property bool showBack: true
    default property alias trailing: slot.data
    signal back

    implicitHeight: 36
    Row {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        Rectangle {
            visible: root.showBack
            width: 28
            height: 28
            radius: 8
            color: backMouse.containsMouse ? Theme.raised : "transparent"
            // For a screen reader (audit UI-6).
            Accessible.role: Accessible.Button
            Accessible.name: "Back"
            Accessible.onPressAction: root.back()
            Icon { anchors.centerIn: parent; name: "chevron-left"; size: 18; color: Theme.subtext }
            MouseArea { id: backMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.back() }
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: root.title
            font.pixelSize: 16
            strong: true
            Accessible.role: Accessible.Heading
            Accessible.name: root.title
        }
    }
    Row {
        id: slot
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
    }
}
