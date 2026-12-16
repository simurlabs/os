import QtQuick
import qs.services

// The keys that work on this panel, shown at its foot.
Item {
    id: root
    property var hints: []   // [[key, label], ...]
    // As tall as its lines: a narrow panel wraps them downward, never over
    // the rows above (ADR 0198).
    implicitHeight: flow.implicitHeight + 14
    Rectangle { anchors.top: parent.top; width: parent.width; height: 1; color: Theme.border }
    Flow {
        id: flow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: 14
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
