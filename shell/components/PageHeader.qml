import QtQuick
import qs.services

// Back arrow, title, the panel's key (ADR 0187) and an optional control on
// the right.
Item {
    id: root
    property string title: ""
    // Back only on a page opened from another (Esc goes back there); a
    // panel opened from the bar or its key closes with Esc.
    property bool showBack: Ui.parentPage !== ""
    // The panel's mark: its icon on a raised square (ADR 0187).
    property string icon: ({ wifi: "wifi", bluetooth: "bluetooth", sound: "volume",
        display: "sun", monitor: "monitor", battery: "zap", calendar: "calendar", power: "power",
        keys: "keyboard", project: "folder", keyboard: "keyboard", media: "music", notifications: "bell" })[Ui.page] || ""
    // The key that opens this panel; by default the open page's.
    property var keys: Shortcuts.of(Ui.page)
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
            radius: Theme.radiusControl
            color: backMouse.containsMouse ? Theme.raised : "transparent"
            // For a screen reader (audit UI-6).
            Accessible.role: Accessible.Button
            Accessible.name: "Back"
            Accessible.onPressAction: root.back()
            Icon { anchors.centerIn: parent; name: "chevron-left"; size: 18; color: Theme.subtext }
            MouseArea { id: backMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.back() }
        }
        Rectangle {
            visible: !root.showBack && root.icon !== ""
            anchors.verticalCenter: parent.verticalCenter
            width: 28
            height: 28
            radius: Theme.radiusControl
            color: Theme.accentSoft
            Icon { anchors.centerIn: parent; name: root.icon; size: 16; color: Theme.accent }
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            leftPadding: 2
            text: root.title
            font.pixelSize: 16
            strong: true
            Accessible.role: Accessible.Heading
            Accessible.name: root.title
        }
        KeyChord {
            anchors.verticalCenter: parent.verticalCenter
            keys: root.keys
            quiet: true
            visible: root.keys.length > 0
        }
    }
    Row {
        id: slot
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
    }
}
