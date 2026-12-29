import QtQuick
import qs.services

// A raised surface: panels, the island, the rail. The shadow is drawn with
// plain rectangles, so it looks the same on every renderer (software
// included) and costs nothing.
Item {
    id: root
    // A theme's own corners, or the windows' radius with Rounded corners
    // on (ADR 0371).
    property real radius: Math.max(Theme.radiusWindow, Appearance.corner)
    property color fill: Theme.surface
    property bool shadow: true
    // Framed as a focused window is: the accent, the windows' width
    // (ADR 0202). Panels, the menu and the tray menu wear it.
    property bool frame: false
    default property alias content: inner.data

    // Square (ADR 0185): one dark slab straight below, a hard drop shadow;
    // stepped rings around a square read as a frame.
    Rectangle {
        visible: root.shadow && root.radius === 0
        x: 0
        y: 6
        width: root.width
        height: root.height
        color: Qt.rgba(0, 0, 0, Theme.dark ? 0.35 : 0.10)
    }
    Repeater {
        model: root.shadow && root.radius > 0 ? 4 : 0
        Rectangle {
            required property int index
            readonly property real spread: 2 + index * 3
            x: -spread
            y: -spread + 6
            width: root.width + spread * 2
            height: root.height + spread * 2
            radius: root.radius > 0 ? root.radius + spread : 0
            color: Qt.rgba(Theme.shadow.r, Theme.shadow.g, Theme.shadow.b, Theme.shadow.a * (0.5 - index * 0.1))
        }
    }
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: root.fill
        border.color: root.frame ? Theme.accent : Theme.border
        border.width: root.frame ? Theme.windowBorder : Theme.borderWidth
    }
    Item {
        id: inner
        anchors.fill: parent
    }
}
