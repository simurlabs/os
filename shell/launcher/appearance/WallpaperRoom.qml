import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components
import "../../services/WallpaperCards.js" as Cards

// The wallpaper changer (ADR 0405): SUPER+CTRL+Space or the menu's
// Wallpapers. The Themes room's row of cards (ADR 0404) for pictures, the
// same look and the same keys: the chosen card about half the screen, its
// name under it, the others smaller and dimmer round it; letters typed
// find a picture, with no box; moving along the row tries the picture on
// the desktop at once; Enter keeps it, Esc puts the one in use back.
//
// Two groups that never mix: the theme in use's own pictures first, then
// one's own (~/Pictures/Wallpapers, then ~/Pictures), each card named
// with its group (WallpaperCards.js).
//
// Made once per screen and only shown, like the Themes room; moving along
// the row moves no layout.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.wallpapersOpen && onThisScreen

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
    WlrLayershell.namespace: "simurvan-wallpapers"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // The theme on the desktop now, as the applied theme file names it
    // (the choice only until that file is read), and its card in `theme
    // list`: its own pictures and its name.
    readonly property string themeInUse: Theme.data.name || (Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme)
    readonly property var themeCard: Themes.list[Themes.indexOf(themeInUse)] ?? null
    readonly property var themePictures: themeCard ? themeCard.pictures || [] : []
    readonly property string themeName: themeCard ? themeCard.display_name || themeCard.name : themeInUse
    // The picture on the desktop now, as the wallpaper draws it.
    readonly property string inUse: Appearance.wallpaper !== "" ? Appearance.wallpaper : Theme.wallpaper
    // The cards: the theme's pictures, then one's own.
    readonly property var cards: Cards.cards(win.themePictures, Appearance.ownPictures, win.themeName)
    // A picture being tried whose card went is put back, so the desktop
    // never shows a picture the row no longer holds.
    onCardsChanged: {
        if (Cards.lost(win.cards, Ui.wallpaperTried))
            Ui.wallpaperTried = "";
    }

    function keep(i) {
        const card = stage.items[i];
        if (card) {
            const value = Cards.keptValue(card.path, Theme.wallpaper);
            if (value !== Appearance.wallpaper)
                Appearance.set({
                    wallpaper: value
                });
        }
        // Appearance's choice changes at once, so the desktop keeps the
        // picture: nothing is put back in between.
        Ui.wallpaperTried = "";
        Ui.wallpapersOpen = false;
    }
    function leave() {
        Ui.wallpaperTried = "";
        Ui.wallpapersOpen = false;
    }

    onOpenChanged: {
        if (open) {
            Themes.load();
            Appearance.refresh();
            stage.begin(win.inUse);
            if (Theme.reducedMotion) {
                stage.opacity = 1;
                veil.opacity = 1;
            } else
                arrive.restart();
            // Once the layer holds the keyboard (it asks for it as it opens).
            Qt.callLater(() => stage.forceActiveFocus());
        } else {
            // Closed any way but Enter (a click elsewhere, another
            // surface): the picture in use comes back.
            Ui.wallpaperTried = "";
            stage.opacity = 0;
            veil.opacity = 0;
        }
    }

    ParallelAnimation {
        id: arrive
        OpacityAnimator {
            target: veil
            from: 0.5
            to: 1
            duration: Theme.motionFast
            easing.type: Theme.curve
        }
        OpacityAnimator {
            target: stage
            from: 0.3
            to: 1
            duration: Theme.motionFast
            easing.type: Theme.curve
        }
        ScaleAnimator {
            target: stage
            from: 0.985
            to: 1
            duration: Theme.motionFast
            easing.type: Theme.curve
        }
    }

    // The veil: the desktop stays in view, the picture being tried on it.
    Rectangle {
        id: veil
        anchors.fill: parent
        visible: win.open
        opacity: 0
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.6 : 0.5)
        MouseArea {
            anchors.fill: parent
            onClicked: win.leave()
        }
    }

    PickerStage {
        id: stage
        anchors.fill: parent
        visible: win.open
        // Closed, the row rests on the one in use, so the pictures it keeps
        // are the ones its next first frame draws (ADR 0412).
        restKey: win.inUse
        focus: win.open
        opacity: 0
        items: win.cards
        keyOf: c => c.path
        words: c => Cards.words(c)
        nameOf: c => Cards.title(c)
        pictureOf: c => c.path
        paletteOf: c => []
        onTried: i => Ui.wallpaperTried = stage.items[i].path
        onKept: i => win.keep(i)
        onPutBack: win.leave()
    }

    // No pictures anywhere: say where they come from, in place of the row.
    Text {
        anchors.centerIn: parent
        visible: win.open && stage.items.length === 0
        text: "No pictures yet: put some in Pictures/Wallpapers"
        color: Theme.text
        font.family: Theme.font
        font.pixelSize: Math.round(20 * Appearance.textScale)
    }

    PerfProbe {
        name: "wallpapers"
        armed: win.open
    }
}
