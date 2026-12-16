import QtQuick
import qs.services

// A rounded segment of the island. Children are laid out in a row.
// `label` says what it shows and opens, for a screen reader (audit UI-6):
// its icons alone say nothing there.
Rectangle {
    id: root
    property color fill: "transparent"
    property color ink: Theme.subtext
    property real spacing: 9
    property real horizontalPadding: 16
    property string label: ""
    default property alias content: row.data
    signal clicked

    Accessible.role: Accessible.Button
    Accessible.name: label
    Accessible.onPressAction: root.clicked()

    implicitWidth: row.implicitWidth + horizontalPadding * 2
    implicitHeight: 44
    width: implicitWidth
    height: implicitHeight
    radius: Theme.radiusControl
    color: fill
    Behavior on color { ColorAnimation { duration: Theme.motion } }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: root.spacing
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
    }
}
