import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.services

// The desktop's wallpaper (ADR 0074): the theme's base on every screen, a
// layer of the shell's own (namespace simurvan-wallpaper, at the bottom).
// The compositor's own colour under it is Zafaran night for every theme
// (`simurvan theme render hyprland`), so the desktop's first frame is the
// night the login screen and its cover are drawn on, and the wallpaper
// appears with the island and the rail as the cover fades. A colour, so
// there is nothing to decode: it is drawn in the shell's first frame.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    anchors { top: true; bottom: true; left: true; right: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Background
    WlrLayershell.namespace: "simurvan-wallpaper"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    color: Theme.ready ? Theme.base : "transparent"

    // Seen once its colour is there (the theme read).
    property bool told: false
    function tell() {
        if (!told && Theme.ready) {
            told = true;
            Ui.handoffScreen("wallpaper");
        }
    }
    Component.onCompleted: tell()
    Connections {
        target: Theme
        function onReadyChanged() { win.tell(); }
    }
}
