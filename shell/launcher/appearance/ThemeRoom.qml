import QtQuick
import qs.services
import qs.components

// The Themes room (ADR 0251, 0404): SUPER+SHIFT+T, the menu's Themes or
// its theme tile. The desktop stays in view, veiled in the theme's base,
// with every theme as a card in one endless row across it: the chosen one
// about half the screen, its name under it, the others smaller and dimmer
// round it. Moving along the row, by the keys or the pointer (ADR 0419),
// tries the theme on the whole shell at once: the bar, the room, the
// wallpaper. Enter keeps it, Esc puts the one
// in use back; letters typed find a theme by its name. Nothing else is on
// screen: the accent and By hour are on the Appearance page.
//
// A card shows the theme's preview when its folder has one, else its
// wallpaper, with its colours in a strip along the bottom.
//
// A part of the rooms' window, which it shares with the wallpaper
// changer (PickerRooms.qml, ADR 0413): made once per screen and only
// shown, like the menu (ADR 0245). Moving along the row moves no layout:
// the cards slide, scale and fade by render-thread animators.
Item {
    id: room
    // Whether it shows, on this screen (PickerRooms.qml).
    property bool open: false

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
            stage.begin(room.inUse);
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
        visible: room.open
        opacity: 0
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.6 : 0.5)
        MouseArea {
            anchors.fill: parent
            onClicked: room.leave()
        }
    }

    PickerStage {
        id: stage
        anchors.fill: parent
        visible: room.open
        // Closed, the row rests on the one in use, so the pictures it keeps
        // are the ones its next first frame draws (ADR 0412).
        restKey: room.inUse
        focus: room.open
        opacity: 0
        items: Themes.list
        keyOf: t => t.name
        words: t => [t.display_name, t.name]
        // A community theme says so under its name (ADR 0420); they come
        // last, after Simurvan's own (`theme list --json`).
        nameOf: t => (t.display_name || t.name) + (t.community ? " \u00b7 " + t.community.section : "")
        // Its preview, else its wallpaper (ADR 0404).
        pictureOf: t => t.preview || t.wallpaper || ""
        paletteOf: t => {
            const c = t.colors || {};
            return [c.base, c.surface, c.accent, c.turquoise, c.success, c.warning, c.danger].filter(x => !!x);
        }
        onTried: i => Themes.tryOn(Themes.list[i].name)
        onKept: i => room.keep(i)
        onPutBack: room.leave()
    }

    PerfProbe {
        name: "themes"
        armed: room.open
    }
}
