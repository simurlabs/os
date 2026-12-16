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
// there is nothing to decode (a picture, ADR 0195, only when chosen). It is held back (transparent: the night
// shows) until the cover has drawn on every screen (Ui.desktopHeld): a
// layer of its own maps as soon as it is drawn, and this one is drawn
// long before the cover's bird and line are (ISO E2E run 48300568058).
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    anchors { top: true; bottom: true; left: true; right: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: WlrLayer.Background
    WlrLayershell.namespace: "simurvan-wallpaper"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    readonly property bool shown: Theme.ready && !Ui.desktopHeld
    color: shown ? Theme.base : "transparent"

    // Seen once its colour is there (the theme read, the cover drawn).
    property bool told: false
    function tell() {
        if (!told && shown) {
            told = true;
            Ui.handoffScreen("wallpaper");
        }
    }
    Component.onCompleted: tell()
    onShownChanged: tell()

    // A picture chosen on the Appearance page, over the theme's colour;
    // decoded once at the screen's size, never kept larger.
    Image {
        anchors.fill: parent
        visible: win.shown && Appearance.wallpaper !== "" && status === Image.Ready
        source: Appearance.wallpaper !== "" ? "file://" + Appearance.wallpaper : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: false
        sourceSize.width: width
        sourceSize.height: height
    }
}
