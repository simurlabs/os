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
// there is nothing to decode first (a picture, ADR 0195 and 0231, comes over it once decoded). It is held back (transparent: the night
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

    // The picture: the one chosen on the Appearance page, else the
    // theme's own (ADR 0231), over the theme's colour; decoded once at the
    // screen's size, never kept larger. It fades in once decoded, so the
    // colour is the first frame either way, and a change crossfades from
    // the picture shown to the next once that one is decoded (ADR 0404):
    // never the colour between two pictures, never the old picture after.
    // A picture tried in the wallpaper changer (ADR 0405) shows first. A
    // picture of another theme is never shown: switching theme shows the
    // new theme's own (Appearance.picture, ADR 0415).
    readonly property string picture: Ui.wallpaperTried !== "" ? Ui.wallpaperTried : Appearance.picture
    WallpaperPicture {
        id: pic
        anchors.fill: parent
        live: win.shown
        picture: win.picture
        // Not drawn while the moving wallpaper covers it (ADR 0363): a full
        // screen of texture under an opaque layer, every frame, for nothing.
        // Uncovered, the picture is there at once, never faded in again
        // (Greptile on #421).
        visible: !moving.covering
    }

    // The moving wallpaper (ADR 0355) over the picture and the colour,
    // which stay under it as the still and the fallback.
    MovingWallpaper {
        id: moving
        anchors.fill: parent
        screen: win.modelData
        picture: win.picture
        enabled: false
        visible: win.shown && drawn
    }

    // ADR 0337: a right click on this screen's empty desktop opens its
    // card in the Display panel. Only the right button: every other click
    // on the desktop is the compositor's, as before.
    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: Ui.openScreen(win.modelData.name)
    }
}
