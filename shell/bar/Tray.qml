import QtQuick
import Quickshell
import Quickshell.Widgets
import Quickshell.Services.SystemTray
import qs.services
import qs.components

// The system tray (ADR 0187): one square per app that lives in the
// background. Click: the app's own action. Right click (or an app that only
// has a menu): its menu, drawn by the shell in the shell's look, never a
// foreign menu.
Row {
    id: root
    property var barWindow: null
    height: parent ? parent.height : 34
    visible: SystemTray.items.values.length > 0

    Repeater {
        model: SystemTray.items
        Item {
            id: cell
            required property var modelData
            width: 34
            height: root.height
            Accessible.role: Accessible.Button
            Accessible.name: modelData.tooltipTitle || modelData.title || modelData.id
            Rectangle {
                anchors.fill: parent
                color: trayMouse.containsMouse || menu.visible ? Theme.raised : "transparent"
            }
            Rectangle {
                anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
                height: 2; color: Theme.accent; visible: menu.visible
            }
            IconImage {
                anchors.centerIn: parent
                implicitSize: 16
                source: cell.modelData.icon
                // Needs attention: full strength; otherwise a touch quieter.
                opacity: cell.modelData.status === 2 ? 1 : 0.88   // 2: NeedsAttention (the tray's Status, shadowed by ours)
            }
            MouseArea {
                id: trayMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                cursorShape: Qt.PointingHandCursor
                onClicked: event => {
                    const m = cell.modelData;
                    if (event.button === Qt.MiddleButton) m.secondaryActivate();
                    else if (event.button === Qt.RightButton || m.onlyMenu) { if (m.hasMenu) menu.visible = !menu.visible; }
                    else m.activate();
                }
                onWheel: event => cell.modelData.scroll(event.angleDelta.y / 120, false)
            }
            TrayMenu {
                id: menu
                handle: cell.modelData.menu
                anchorItem: cell
                barWindow: root.barWindow
            }
        }
    }
}
