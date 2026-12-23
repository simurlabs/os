import QtQuick
import qs.services

// How a panel row answers (ADR 0200). It sits behind the row's content and
// gives every row the same answers, so a person never wonders what happened:
//  - chosen: a quiet square fill, never an edge at the row's start;
//  - under the pointer: a fainter fill;
//  - busy: a short line running along the row's foot while the system
//    works (connecting, pairing), so waiting is never silent;
//  - armed: a red fill when a second press would undo something.
// Colours ease over Theme.motion; none with reduced motion.
Item {
    id: root
    property bool selected: false
    property bool busy: false
    property bool armed: false
    // ADR 0297 (Saman, 2026-12-24): under the pointer, a soft white line
    // along the row's foot too, for the rows that ask for it (Wi-Fi).
    property bool ring: false
    readonly property bool hovered: hover.hovered
    anchors.fill: parent
    anchors.leftMargin: -8
    anchors.rightMargin: -8
    z: -1

    HoverHandler { id: hover }

    Rectangle {
        anchors.fill: parent
        // Softly rounded inside the square panel (ADR 0246).
        radius: Theme.radiusSmall
        color: root.armed ? Theme.dangerSoft
             : root.selected ? Theme.raised
             : root.hovered ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5)
             : "transparent"
        Behavior on color { ColorAnimation { duration: Theme.motion } }
    }

    Rectangle {
        visible: root.ring && root.hovered && !root.armed && !root.busy
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 1
        color: Qt.alpha(Theme.text, 0.30)
    }

    // Working: a quarter-wide line crossing the foot, again and again.
    Rectangle {
        id: run
        visible: root.busy
        anchors.bottom: parent.bottom
        width: parent.width / 4
        height: 2
        color: Theme.accent
        x: 0
        NumberAnimation on x {
            running: root.busy && !Theme.reducedMotion
            loops: Animation.Infinite
            from: -run.width
            to: root.width
            duration: 900
        }
    }
}
