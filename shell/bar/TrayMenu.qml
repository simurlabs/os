import QtQuick
import Quickshell
import qs.services
import qs.components

// A tray app's menu in the shell's look (ADR 0187): square, saffron
// highlight, a submenu opening in place. Esc or a click outside closes it.
PopupWindow {
    id: root
    property var handle: null
    property Item anchorItem: null
    property var barWindow: null
    // The submenu open, if any (its entry), shown in place of the menu.
    property var sub: null

    anchor.window: barWindow
    anchor.item: anchorItem
    anchor.edges: Ui.barOnTop ? Edges.Bottom : Edges.Top
    anchor.gravity: Ui.barOnTop ? Edges.Bottom : Edges.Top
    // Room around the card for its shadow (ADR 0247): the window is that
    // much larger on every side and that much further, so the card itself
    // sits where it always did, 8 px from the bar.
    readonly property int room: 28
    anchor.margins.top: Ui.barOnTop ? 8 - room : -8 + room
    implicitWidth: 240 + room * 2
    implicitHeight: list.implicitHeight + 12 + room * 2
    color: "transparent"
    onVisibleChanged: if (!visible) root.sub = null

    QsMenuOpener { id: opener; menu: root.sub !== null ? root.sub : root.handle }

    // The shell's surface (ADR 0245, 0247): square, no line around it.
    // Only the card takes the pointer; its shadow lets clicks through.
    mask: Region { item: card }
    Surface {
        id: card
        anchors.fill: parent
        anchors.margins: root.room
        Column {
            id: list
            x: 6; y: 6
            width: parent.width - 12
            Repeater {
                model: opener.children
                Item {
                    id: entry
                    required property var modelData
                    width: list.width
                    height: modelData.isSeparator ? 9 : 32
                    Rectangle {
                        visible: entry.modelData.isSeparator
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width; height: Theme.borderWidth; color: Theme.border
                    }
                    Rectangle {
                        visible: !entry.modelData.isSeparator
                        anchors.fill: parent
                        color: rowMouse.containsMouse && entry.modelData.enabled ? Theme.accentSoft : "transparent"
                        Row {
                            anchors.left: parent.left; anchors.leftMargin: 10
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 8
                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: entry.modelData.checkState === Qt.Checked
                                name: "check"; size: 14; color: Theme.accent
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: (entry.modelData.text || "").replace(/_/g, "")
                                color: entry.modelData.enabled ? (rowMouse.containsMouse ? Theme.accent : Theme.text) : Theme.muted
                                width: Math.min(implicitWidth, list.width - 50)
                            }
                        }
                        Icon {
                            visible: entry.modelData.hasChildren
                            anchors.right: parent.right; anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            name: "chevron-right"; size: 14; color: Theme.muted
                        }
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: entry.modelData.enabled
                            onClicked: {
                                if (entry.modelData.hasChildren) { root.sub = entry.modelData; return; }
                                entry.modelData.triggered();
                                root.visible = false;
                            }
                        }
                    }
                }
            }
        }
    }
}
