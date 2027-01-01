import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The Themes room (ADR 0251, 0404): SUPER+SHIFT+T, the menu's Themes or
// its theme tile. The desktop stays in view, veiled in the theme's base,
// with every theme as a card in one endless row across it: the chosen one
// about half the screen, its name under it, the others smaller and dimmer
// round it. Moving along the row tries the theme on the whole shell at
// once: the bar, the room, the wallpaper. Enter keeps it, Esc puts the one
// in use back; letters typed find a theme by its name. Nothing else is on
// screen: the accent and By hour are on the Appearance page.
//
// A card shows the theme's preview when its folder has one, else its
// wallpaper, with its colours in a strip along the bottom.
//
// Made once per screen and only shown, like the menu (ADR 0245); moving
// along the row moves no layout: the cards slide, scale and fade by
// render-thread animators.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.themesOpen && onThisScreen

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
    WlrLayershell.namespace: "simurvan-themes"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // The theme showing now: By hour's pick while it is on (ADR 0251).
    readonly property string inUse: Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme

    function keep(i) {
        const t = Themes.list[i];
        if (t)
            Themes.keep(t.name);
        Ui.themesOpen = false;
    }
    function leave() {
        Themes.putBack();
        Ui.themesOpen = false;
    }

    onOpenChanged: {
        if (open) {
            Themes.load();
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
            // surface): the theme in use comes back.
            Themes.putBack();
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

    // The veil: the desktop stays in view, in the theme being tried.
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
        items: Themes.list
        keyOf: t => t.name
        words: t => [t.display_name, t.name]
        nameOf: t => t.display_name || t.name
        // Its preview, else its wallpaper (ADR 0404).
        pictureOf: t => t.preview || t.wallpaper || ""
        paletteOf: t => {
            const c = t.colors || {};
            return [c.base, c.surface, c.accent, c.turquoise, c.success, c.warning, c.danger].filter(x => !!x);
        }
        onTried: i => Themes.tryOn(Themes.list[i].name)
        onKept: i => win.keep(i)
        onPutBack: win.leave()
    }

    PerfProbe {
        name: "themes"
        armed: win.open
    }
}
