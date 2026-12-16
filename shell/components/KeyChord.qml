import QtQuick
import qs.services

// A key chord as square keycaps: SUPER CTRL W (ADR 0187).
Row {
    id: root
    property var keys: []
    property bool quiet: false
    spacing: 3
    Repeater {
        model: root.keys
        Rectangle {
            required property string modelData
            width: Math.max(18, cap.implicitWidth + 10)
            height: 18
            radius: Theme.radiusControl
            color: root.quiet ? "transparent" : Theme.raised
            border.color: Theme.border
            border.width: Theme.borderWidth
            Text {
                id: cap
                anchors.centerIn: parent
                text: parent.modelData
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.weight: Font.Medium
                color: Theme.subtext
            }
        }
    }
}
