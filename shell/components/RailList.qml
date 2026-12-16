import QtQuick
import qs.services

// The project list inside the rail: icon chips, and names in the switcher.
Card {
    id: root
    property bool withNames: false
    property int selected: -1
    signal picked(int index)

    height: col.implicitHeight + 20

    Column {
        id: col
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 10
        spacing: 6

        Repeater {
            model: Projects.list
            Item {
                required property var modelData
                required property int index
                readonly property bool current: modelData.name === Projects.currentName
                readonly property bool sel: root.selected === index
                readonly property bool hasIcon: modelData.icon !== null && modelData.icon !== undefined && modelData.icon !== ""
                // For a screen reader (audit UI-6): its icon or initial alone
                // says nothing there.
                Accessible.role: Accessible.Button
                Accessible.name: "Project " + modelData.name + (current ? ", current" : "")
                Accessible.onPressAction: root.picked(index)
                width: col.width
                height: 44
                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusControl
                    color: parent.current ? Theme.accentSoft : (parent.sel ? Theme.raised : "transparent")
                    border.color: Theme.accent
                    border.width: parent.sel ? 2 : 0
                }
                Rectangle {
                    visible: parent.current
                    x: -10
                    anchors.verticalCenter: parent.verticalCenter
                    width: 3
                    height: 20
                    radius: Theme.radiusControl
                    color: Theme.accent
                }
                Item {
                    id: glyph
                    width: 44
                    height: 44
                    Icon {
                        anchors.centerIn: parent
                        visible: parent.parent.hasIcon
                        name: modelData.icon || ""
                        color: parent.parent.current ? Theme.accent : Theme.subtext
                    }
                    Label {
                        anchors.centerIn: parent
                        visible: !parent.parent.hasIcon
                        text: modelData.name.charAt(0).toUpperCase()
                        strong: true
                        font.pixelSize: 17
                        color: parent.parent.current ? Theme.accent : Theme.subtext
                    }
                }
                Label {
                    visible: root.withNames
                    anchors.left: glyph.right
                    anchors.right: num.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.name
                    strong: parent.current
                    color: parent.current ? Theme.accent : Theme.text
                }
                Label {
                    id: num
                    visible: root.withNames && index < 9
                    anchors.right: parent.right
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: String(index + 1)
                    small: true
                    color: Theme.muted
                }
                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.picked(index)
                }
            }
        }

        Item {
            readonly property bool sel: root.selected === Projects.list.length
            Accessible.role: Accessible.Button
            Accessible.name: "Add a project"
            Accessible.onPressAction: root.picked(Projects.list.length)
            width: col.width
            height: 44
            Rectangle {
                anchors.fill: parent
                radius: Theme.radiusControl
                color: parent.sel ? Theme.raised : "transparent"
                border.color: Theme.accent
                border.width: parent.sel ? 2 : 0
            }
            Icon { x: 12; anchors.verticalCenter: parent.verticalCenter; name: "plus"; color: Theme.subtext }
            Label {
                visible: root.withNames
                x: 44
                anchors.verticalCenter: parent.verticalCenter
                text: "Add a project…"
                color: Theme.subtext
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.picked(Projects.list.length) }
        }
    }
}
