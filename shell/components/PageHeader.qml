import QtQuick
import qs.services

// Back arrow, title and an optional control on the right. Nothing else
// (ADR 0208): the panel's key lives in the menu and the keys panel.
Item {
    id: root
    property string title: ""
    // Back only on a page opened from another (Esc goes back there); a
    // panel opened from the bar or its key closes with Esc.
    property bool showBack: Ui.parentPage !== ""
    default property alias trailing: slot.data
    signal back

    implicitHeight: 40
    Row {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        Rectangle {
            visible: root.showBack
            width: 28
            height: 28
            radius: Theme.radiusSmall
            color: (backMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
            // For a screen reader (audit UI-6).
            Accessible.role: Accessible.Button
            Accessible.name: "Back"
            Accessible.onPressAction: root.back()
            Icon {
                anchors.centerIn: parent
                name: "chevron-left"
                size: 18
                color: Theme.subtext
            }
            MouseArea {
                id: backMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.back()
            }
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            leftPadding: 2
            text: root.title
            font.pixelSize: 15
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
