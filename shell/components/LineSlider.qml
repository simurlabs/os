import QtQuick
import qs.services

// A slider for a live tile (ADR 0245): a thin track, the accent up to the
// value, a round knob. Dragging or a click moves it in the same frame and
// says moved(v); the value itself comes back from the system. Left and
// Right move it by `step` where the tile hands it the keys.
Item {
    id: root
    property real value: 0      // 0..1
    property bool muted: false
    property string icon: "volume"
    signal moved(real v)
    signal iconPressed

    implicitHeight: 30
    // A level reads left to right in either direction of the shell.
    LayoutMirroring.enabled: false
    LayoutMirroring.childrenInherit: true
    Accessible.role: Accessible.Slider
    Accessible.name: "Volume"

    Item {
        id: lead
        width: 22
        height: 22
        anchors.verticalCenter: parent.verticalCenter
        Icon {
            anchors.centerIn: parent
            name: root.muted ? "volume-x" : root.icon
            size: 18
            weight: 2
            color: root.muted ? Theme.muted : Theme.subtext
        }
        TapHandler {
            onTapped: root.iconPressed()
        }
    }
    Item {
        id: track
        anchors.left: lead.right
        anchors.leftMargin: 10
        anchors.right: parent.right
        anchors.rightMargin: 9
        anchors.verticalCenter: parent.verticalCenter
        height: 22
        readonly property real at: Math.max(0, Math.min(1, root.muted ? 0 : root.value)) * width
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width
            height: 4
            radius: height / 2
            // ADR 0302: the groove is the shell's glass.
            color: Theme.glassHover
            border.width: 1
            border.color: Theme.glassEdge
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: track.at
            height: 4
            radius: height / 2
            color: root.muted ? Theme.muted : Theme.accent
        }
        Rectangle {
            x: track.at - width / 2
            anchors.verticalCenter: parent.verticalCenter
            width: drag.pressed ? 20 : 16
            height: width
            radius: width / 2
            color: Theme.text
        }
        MouseArea {
            id: drag
            anchors.fill: parent
            anchors.margins: -6
            cursorShape: Qt.PointingHandCursor
            preventStealing: true
            function set(mx) {
                root.moved(Math.max(0, Math.min(1, (mx - 6) / track.width)));
            }
            onPressed: m => set(m.x)
            onPositionChanged: m => {
                if (pressed)
                    set(m.x);
            }
        }
    }
}
