import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services

// The window of the Themes room and the wallpaper changer (ADR 0413): one
// per screen, made once and only shown, like the menu (ADR 0245). The two
// rooms never open together (Ui), so they share it: at rest the desktop
// carries one clear surface for them, not two, and opening either makes
// nothing. Each room is a part of it with its own veil, row, keys and
// probe (ThemeRoom.qml, WallpaperRoom.qml).
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: (Ui.themesOpen || Ui.wallpapersOpen) && onThisScreen

    visible: true
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    mask: open ? null : closedMask
    Region {
        id: closedMask
    }
    WlrLayershell.namespace: "simurvan-rooms"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    ThemeRoom {
        anchors.fill: parent
        open: Ui.themesOpen && win.onThisScreen
    }
    WallpaperRoom {
        anchors.fill: parent
        open: Ui.wallpapersOpen && win.onThisScreen
    }
}
