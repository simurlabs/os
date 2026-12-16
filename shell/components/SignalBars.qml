import QtQuick
import qs.services

// A signal as four square bars rising left to right (ADR 0197): lit up to
// the strength, the rest a quiet outline. 0 to 100.
Row {
    id: root
    property int signal: 0
    property color color: Theme.accent
    property int barWidth: 3
    property int tall: 14
    readonly property int lit: signal >= 75 ? 4 : signal >= 50 ? 3 : signal >= 25 ? 2 : signal > 0 ? 1 : 0
    spacing: 2
    Accessible.role: Accessible.Indicator
    Accessible.name: "Signal " + signal + " percent"
    Repeater {
        model: 4
        Rectangle {
            required property int index
            anchors.bottom: parent.bottom
            width: root.barWidth
            height: Math.round(root.tall * (index + 1) / 4)
            color: index < root.lit ? root.color : Theme.border
        }
    }
}
