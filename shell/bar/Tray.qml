import QtQuick
import Quickshell
import Quickshell.Widgets
import Quickshell.Services.SystemTray
import qs.services
import qs.components

// The system tray (ADR 0187): one square per app that lives in the
// background. Click: the app's own action. Right click (or an app that only
// has a menu): its menu, drawn by the shell in the shell's look, never a
// foreign menu. A row along a bar on the top or the bottom, a column on a
// side (ADR 0282).
Grid {
    id: root
    property var barWindow: null
    rows: Ui.barVertical ? -1 : 1
    columns: Ui.barVertical ? 1 : -1
    // Bar.qml's Loader sizes the tray by this (ADR 0263).
    readonly property bool shown: SystemTray.items.values.length > 0
    visible: shown

    Repeater {
        model: SystemTray.items
        Item {
            id: cell
            required property var modelData
            width: Ui.barThickness
            height: Ui.barThickness
            Accessible.role: Accessible.Button
            Accessible.name: modelData.tooltipTitle || modelData.title || modelData.id
            // Answers like every bar cell (ADR 0256); open while its menu is.
            CellFace {
                hovered: trayHover.hovered && !Ui.keysShown
                pressed: trayMouse.pressed
                open: menu.visible
                press: trayIcon
            }
            HoverHandler { id: trayHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor; onPointChanged: if (hovered) Ui.pointerMoved(trayHover.point.scenePosition) }
            // ADR 0374: never the missing-icon checkerboard, and a
            // one-colour icon in the theme's text colour.
            TrayIcon {
                id: trayIcon
                anchors.centerIn: parent
                size: Theme.barIcon
                source: cell.modelData.icon
                appId: cell.modelData.id || ""
                title: cell.modelData.title || ""
                // Needs attention: full strength; otherwise a touch quieter.
                opacity: cell.modelData.status === 2 ? 1 : 0.88   // 2: NeedsAttention (the tray's Status, shadowed by ours)
            }
            MouseArea {
                id: trayMouse
                anchors.fill: parent
                acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                onClicked: event => {
                    const m = cell.modelData;
                    Ui.close();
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
