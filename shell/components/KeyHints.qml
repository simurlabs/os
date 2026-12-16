import QtQuick
import qs.services

// The keys that work on this panel, shown at its foot once the keyboard is
// in use (ADR 0208): quiet words, no boxes, no line above.
Item {
    id: root
    property var hints: []   // [[key, label], ...]
    visible: Ui.keysShown
    // As tall as its lines: a narrow panel wraps them downward, never over
    // the rows above (ADR 0198).
    implicitHeight: visible ? flow.implicitHeight + 14 : 0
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
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData[0]
                    small: true
                    font.weight: Font.DemiBold
                    color: Theme.subtext
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData[1]
                    small: true
                    color: Theme.muted
                }
            }
        }
    }
}
