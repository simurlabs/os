import QtQuick
import qs.services

// ADR 0302: the value of a slider while the hand holds it, in a small
// pane of the shell's glass just above the knob. It follows the knob in
// the same frame, comes in quickly and leaves softly (render-thread
// opacity), stays inside its track, and is never there at rest.
Rectangle {
    id: root
    property bool shown: false
    property string text: ""
    // The knob's centre, and the track it must stay inside.
    property real at: 0
    property real span: 0

    width: words.implicitWidth + 16
    height: words.implicitHeight + 8
    x: Math.max(0, Math.min(span - width, at - width / 2))
    radius: Math.min(height / 2, Theme.radiusPill)
    color: Qt.tint(Theme.surface, Theme.glassPressed)
    border.width: 1
    border.color: Theme.glassEdge
    opacity: shown ? 1 : 0
    // Drawn while shown or fading: an animator writes the opacity only when
    // it ends, so the value is there from the first frame of a short drag.
    visible: shown || fade.running
    Behavior on opacity {
        OpacityAnimator {
            id: fade
            duration: root.shown ? Theme.glassIn : Theme.glassOut
        }
    }
    Label {
        id: words
        anchors.centerIn: parent
        text: root.text
        small: true
        strong: true
        elide: Text.ElideNone
        font.features: {
            "tnum": 1
        }
    }
}
