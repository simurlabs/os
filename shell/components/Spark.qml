import QtQuick
import qs.services

// A live rate as square columns, newest on the right (ADR 0197): its
// label and value above, the last 40 readings below, scaled to the
// largest of them.
Item {
    id: root
    property string label: ""
    property string value: ""
    property var history: []
    property color color: Theme.accent
    readonly property real peak: Math.max(1, ...history)
    implicitHeight: 58
    Accessible.role: Accessible.Indicator
    Accessible.name: label + " " + value

    Text {
        id: lab
        anchors.left: parent.left
        anchors.top: parent.top
        text: root.label
        font.family: Theme.font
        font.features: { "tnum": 1 }
        font.pixelSize: 11
        color: Theme.muted
    }
    Text {
        anchors.right: parent.right
        anchors.baseline: lab.baseline
        text: root.value
        font.family: Theme.font
        font.features: { "tnum": 1 }
        font.pixelSize: 12
        font.weight: Font.Medium
        color: Theme.text
    }
    Row {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 34
        spacing: 1
        layoutDirection: Qt.RightToLeft
        Repeater {
            model: 40
            Rectangle {
                required property int index
                // Newest first from the right.
                readonly property int at: root.history.length - 1 - index
                readonly property real v: at >= 0 ? root.history[at] : 0
                anchors.bottom: parent.bottom
                width: Math.max(1, (root.width - 39) / 40)
                height: at >= 0 ? Math.max(2, Math.round(34 * v / root.peak)) : 2
                color: at >= 0 && v > 0 ? root.color : Theme.border
                opacity: at >= 0 ? 1 - index * 0.015 : 0.5
            }
        }
    }
}
