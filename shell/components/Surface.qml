import QtQuick
import qs.services

// The shell's own surface (ADR 0245): the menu's card, and in time every
// panel's. Opaque, square at its outer corners on every theme, no line
// around it; it stands off the desktop by one soft, wide shadow, a single
// pre-blurred picture drawn as nine pieces (art/shadow.png), so it costs
// the same as a rectangle on every renderer and never blurs anything live.
Item {
    id: root
    property color fill: Theme.surface
    property bool shadow: true
    default property alias content: inner.data

    BorderImage {
        visible: root.shadow
        source: "art/shadow.png"
        anchors.fill: parent
        anchors.margins: -48
        anchors.topMargin: -40
        anchors.bottomMargin: -58
        border {
            left: 72
            right: 72
            top: 72
            bottom: 72
        }
        // Darker on a dark theme, where the desktop is dark too.
        opacity: Theme.dark ? 0.8 : 0.24
        smooth: true
        cache: true
    }
    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusOuter
        color: root.fill
    }
    Item {
        id: inner
        anchors.fill: parent
    }
}
