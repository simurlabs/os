import QtQuick
import qs.services

// A square button with one icon (ADR 0190): move up, move down, remove.
// `label` names it for a screen reader and for its tooltip.
Rectangle {
    id: root
    property string name: ""
    property string label: ""
    property real size: 16
    signal clicked

    implicitWidth: 28
    implicitHeight: 28
    color: mouse.containsMouse && enabled ? Theme.raised : "transparent"
    opacity: enabled ? 1 : 0.35
    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: if (root.enabled) root.clicked()

    Icon { anchors.centerIn: parent; name: root.name; size: root.size; color: mouse.containsMouse ? Theme.text : Theme.subtext }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: if (root.enabled) root.clicked()
    }
}
