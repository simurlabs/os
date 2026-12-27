import QtQuick
import qs.services

// A square button with one icon (ADR 0190): move up, move down, remove.
// `label` names it for a screen reader and for its tooltip. `tabStop`
// makes Tab reach it, Enter or Space press it and the accent ring show
// where it is (ADR 0255: the menu's pages' Back).
Rectangle {
    id: root
    property string name: ""
    property string label: ""
    property real size: 16
    property bool tabStop: false
    signal clicked
    activeFocusOnTab: root.tabStop
    Keys.onPressed: event => {
        Ui.key(event);
        if (root.enabled && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space)) {
            root.clicked();
            event.accepted = true;
        }
    }
    FocusRing {}

    implicitWidth: 28
    implicitHeight: 28
    // ADR 0298: the shell's glass under the pointer.
    color: (mouse.containsMouse && !Ui.keysShown) && enabled ? (mouse.pressed ? Theme.glassPressed : Theme.glassHover) : "transparent"
    opacity: enabled ? 1 : 0.35
    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: if (root.enabled) root.clicked()

    Icon { anchors.centerIn: parent; name: root.name; size: root.size; color: (mouse.containsMouse && !Ui.keysShown) ? Theme.text : Theme.subtext }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        // ADR 0346: it also sits outside the menu, so it reports its own
        // real pointer moves.
        onPositionChanged: m => Ui.pointerMoved(mapToItem(null, m.x, m.y))
        onClicked: if (root.enabled) root.clicked()
    }
}
