import QtQuick
import qs.services

// A tab of the menu's strip (ADR 0245): a softly rounded tile with a line
// icon and its name under it. The chosen tab is a tile filled with the
// accent and a dark icon; the others are quiet until the pointer is on
// them. A press answers in the same frame (the tile dips), the colour
// eases in Theme.motionFast. It takes the keys too (ADR 0255): Tab
// reaches the strip, and the tab with them wears the accent ring.
Item {
    id: root
    property string icon: ""
    property string title: ""
    property bool active: false
    // The keyboard's ring: while it has the keys, or while the menu says
    // the strip's keys are on it (ADR 0255).
    property bool ring: activeFocus
    signal picked

    implicitWidth: 72
    implicitHeight: 70
    Accessible.role: Accessible.PageTab
    Accessible.name: root.title
    Accessible.selected: root.active
    Accessible.onPressAction: root.picked()
    Accessible.focusable: true
    activeFocusOnTab: true

    Rectangle {
        id: well
        width: 44
        height: 44
        radius: Theme.radiusInner
        anchors.horizontalCenter: parent.horizontalCenter
        y: 2
        color: root.active ? Theme.accent : press.pressed ? Theme.glassPressed : (hover.hovered && !Ui.keysShown) ? Theme.glassHover : "transparent"
        scale: press.pressed ? 0.94 : 1
        Behavior on color {
            ColorAnimation {
                duration: Theme.motionFast
            }
        }
        Icon {
            anchors.centerIn: parent
            name: root.icon
            size: 22
            weight: 2
            color: root.active ? Theme.accentInk : (hover.hovered && !Ui.keysShown) ? Theme.text : Theme.subtext
        }
    }
    // The keyboard's ring, around the tile, a step out from it.
    Rectangle {
        anchors.fill: well
        anchors.margins: -3
        radius: Theme.rounded ? well.radius + 3 : 0
        color: "transparent"
        border.color: Theme.accent
        border.width: 2
        visible: root.ring
    }
    Label {
        anchors.top: well.bottom
        anchors.topMargin: 5
        anchors.horizontalCenter: parent.horizontalCenter
        text: root.title
        font.pixelSize: Math.round(12 * Appearance.textScale)
        font.weight: root.active ? Font.DemiBold : Font.Medium
        color: root.active ? Theme.text : Theme.subtext
    }
    HoverHandler {
        id: hover
        cursorShape: Qt.PointingHandCursor
    }
    TapHandler {
        id: press
        onTapped: root.picked()
    }
}
