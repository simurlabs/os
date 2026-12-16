import QtQuick
import qs.services

// The keys that work on this panel, shown at its foot.
Item {
    id: root
    property var hints: []   // [[key, label], ...]
    implicitHeight: 34
    Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: Theme.border }
    Flow {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        spacing: 14
        Repeater {
            model: root.hints
            Row {
                required property var modelData
                spacing: 5
                Rectangle {
                    width: keyText.implicitWidth + 12
                    height: 20
                    radius: Theme.radiusControl
                    color: Theme.raised
                    border.color: Theme.border
                    border.width: 1
                    Label { id: keyText; anchors.centerIn: parent; text: modelData[0]; font.pixelSize: 11; color: Theme.subtext }
                }
                Label { anchors.verticalCenter: parent.verticalCenter; text: modelData[1]; small: true; color: Theme.muted }
            }
        }
    }
}
