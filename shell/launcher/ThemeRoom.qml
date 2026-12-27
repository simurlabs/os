import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The Themes room (ADR 0251): SUPER+SHIFT+T, the menu's Themes or its
// theme tile. The desktop stays in view, lightly veiled, with every theme
// as a small desktop in one row across it. Moving along the row tries the
// theme on the whole shell at once: the bar, the room, the wallpaper.
// Enter keeps it, Esc puts the one in use back; Tab reaches the accents
// and By hour. Nothing else is on screen.
//
// Made once per screen and only shown, like the menu (ADR 0245); it
// arrives with render-thread animators, and moving along the row moves no
// layout: the row jumps, the cards' scale and the ring fade.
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

    // The accents `simurvan appearance` knows (appearance_panel.rs
    // ACCENTS), dark and light.
    readonly property var accents: [
        {
            id: "theme",
            title: "The theme's",
            color: "",
            light: ""
        },
        {
            id: "saffron",
            title: "Saffron",
            color: "#D9B66C",
            light: "#8A6414"
        },
        {
            id: "teal",
            title: "Teal",
            color: "#5FC4B8",
            light: "#0A6E6D"
        },
        {
            id: "pomegranate",
            title: "Pomegranate",
            color: "#EE7B6E",
            light: "#B23A2E"
        },
        {
            id: "pistachio",
            title: "Pistachio",
            color: "#A3C76F",
            light: "#4E6E1C"
        },
        {
            id: "rose",
            title: "Rose",
            color: "#E595B3",
            light: "#A33A64"
        },
        {
            id: "lapis",
            title: "Lapis",
            color: "#86A8FF",
            light: "#1D44C2"
        }
    ]
    // Where the keys are: the row of themes, or the accents and By hour.
    property string zone: "themes"
    property int accentAt: 0
    readonly property var current: Themes.list[row.currentIndex] || ({})
    // The theme showing now: By hour's pick while it is on (ADR 0251).
    readonly property string inUse: Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme
    readonly property bool kept: inUse === current.name

    // The theme the person moved to on this visit ("" before they move).
    property string tried: ""
    function go(i) {
        const n = Themes.list.length;
        if (n === 0)
            return;
        row.currentIndex = (i + n) % n;
        win.tried = Themes.list[row.currentIndex].name;
        Themes.tryOn(win.tried);
    }
    function keep() {
        if (win.current.name)
            Themes.keep(win.current.name);
        Ui.themesOpen = false;
    }
    function leave() {
        Themes.putBack();
        Ui.themesOpen = false;
    }

    onOpenChanged: {
        if (open) {
            Themes.load();
            win.tried = "";
            win.zone = "themes";
            const i = Themes.indexOf(win.inUse);
            row.currentIndex = i < 0 ? 0 : i;
            win.accentAt = Math.max(0, win.accents.findIndex(a => a.id === Appearance.choice.accent));
            if (Theme.reducedMotion) {
                stage.opacity = 1;
                veil.opacity = 1;
            } else
                arrive.restart();
            Qt.callLater(() => keys.forceActiveFocus());
        } else {
            // Closed any way but Enter (a click elsewhere, another
            // surface): the theme in use comes back.
            Themes.putBack();
            stage.opacity = 0;
            veil.opacity = 0;
        }
    }
    Connections {
        target: Themes
        // Read again on a later visit: the card the person moved to stays.
        function onListChanged() {
            if (!win.open)
                return;
            const i = Themes.indexOf(win.tried !== "" ? win.tried : win.inUse);
            row.currentIndex = i < 0 ? 0 : i;
        }
    }

    ParallelAnimation {
        id: arrive
        OpacityAnimator {
            target: veil
            from: 0.4
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
        OpacityAnimator {
            target: stage
            from: 0.2
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
        ScaleAnimator {
            target: stage
            from: 0.98
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
    }

    // The veil: the desktop stays in view, in the theme being tried.
    Rectangle {
        id: veil
        anchors.fill: parent
        visible: win.open
        opacity: 0
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.62 : 0.55)
        MouseArea {
            anchors.fill: parent
            onClicked: win.leave()
        }
    }

    FocusScope {
        id: keys
        anchors.fill: parent
        visible: win.open
        focus: win.open

        Keys.onPressed: event => {
            Ui.key(event, true);
            const k = event.key;
            if (k === Qt.Key_Escape) {
                win.leave();
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
                if (win.zone === "accents")
                    Themes.chooseAccent(win.current.name, win.accents[win.accentAt].id);
                else
                    win.keep();
            } else if (k === Qt.Key_Tab || k === Qt.Key_Backtab) {
                win.zone = win.zone === "themes" ? "accents" : "themes";
            } else if (k === Qt.Key_Left || k === Qt.Key_H) {
                if (win.zone === "themes")
                    win.go(row.currentIndex - 1);
                else
                    win.accentAt = (win.accentAt + win.accents.length - 1) % win.accents.length;
            } else if (k === Qt.Key_Right || k === Qt.Key_L) {
                if (win.zone === "themes")
                    win.go(row.currentIndex + 1);
                else
                    win.accentAt = (win.accentAt + 1) % win.accents.length;
            } else if (k === Qt.Key_Home) {
                win.go(0);
            } else if (k === Qt.Key_End) {
                win.go(Themes.list.length - 1);
            } else if (k === Qt.Key_Down) {
                win.zone = "accents";
            } else if (k === Qt.Key_Up) {
                win.zone = "themes";
            } else if (k === Qt.Key_B) {
                Themes.toggleByHour();
            } else if (k === Qt.Key_Space && win.zone === "accents") {
                Themes.chooseAccent(win.current.name, win.accents[win.accentAt].id);
            } else {
                return;
            }
            event.accepted = true;
        }

        Item {
            id: stage
            anchors.fill: parent
            opacity: 0

            ColumnLayout {
                anchors.centerIn: parent
                width: parent.width
                spacing: 0

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: "Themes"
                    color: Theme.subtext
                    font.pixelSize: Math.round(13 * Appearance.textScale)
                    font.weight: Font.DemiBold
                }

                // Every theme in one endless row; the one tried stays in the
                // middle and the row turns under it.
                PathView {
                    id: row
                    Layout.fillWidth: true
                    Layout.topMargin: 22
                    Layout.preferredHeight: 205
                    readonly property real step: 264 + 28
                    model: Themes.list
                    interactive: false
                    pathItemCount: Math.min(7, Themes.list.length)
                    preferredHighlightBegin: 0.5
                    preferredHighlightEnd: 0.5
                    highlightRangeMode: PathView.StrictlyEnforceRange
                    highlightMoveDuration: 0
                    path: Path {
                        startX: row.width / 2 - row.step * row.pathItemCount / 2
                        startY: row.height / 2
                        PathLine {
                            x: row.width / 2 + row.step * row.pathItemCount / 2
                            y: row.height / 2
                        }
                    }
                    delegate: Item {
                        id: slot
                        required property var modelData
                        required property int index
                        readonly property bool here: PathView.isCurrentItem
                        width: 264
                        height: 205
                        ThemeCard {
                            id: card
                            y: 14
                            theme: slot.modelData
                            chosen: slot.here && win.zone === "themes"
                            transformOrigin: Item.Center
                            scale: slot.here ? 1 : 0.84
                            opacity: slot.here ? 1 : 0.62
                            Behavior on scale {
                                ScaleAnimator {
                                    duration: Theme.motionFast
                                    easing.type: Theme.curve
                                }
                            }
                            Behavior on opacity {
                                OpacityAnimator {
                                    duration: Theme.motionFast
                                    easing.type: Theme.curve
                                }
                            }
                            onPicked: {
                                win.zone = "themes";
                                win.go(slot.index);
                            }
                            onKept: {
                                win.go(slot.index);
                                win.keep();
                            }
                        }
                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            text: slot.modelData.display_name || ""
                            small: true
                            color: Theme.muted
                            opacity: slot.here ? 0 : 1
                        }
                    }
                }

                // The theme tried, in words.
                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 10
                    text: win.current.display_name || ""
                    font.pixelSize: Math.round(30 * Appearance.textScale)
                    font.weight: Font.DemiBold
                }
                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 4
                    text: (win.current.description || "") + (win.current.variant ? "  ·  " + (win.current.variant === "light" ? "Light" : "Dark") : "") + (win.current.own ? "  ·  Yours" : "") + (win.kept ? "  ·  In use" : "")
                    color: Theme.subtext
                }

                // The accent and By hour.
                Row {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 30
                    spacing: 10
                    Repeater {
                        model: win.accents
                        Item {
                            id: chip
                            required property var modelData
                            required property int index
                            readonly property bool on: Appearance.choice.accent === modelData.id
                            width: 30
                            height: 30
                            Accessible.role: Accessible.RadioButton
                            Accessible.name: "Accent: " + modelData.title
                            Accessible.checked: on
                            Rectangle {
                                anchors.fill: parent
                                anchors.margins: -4
                                color: "transparent"
                                border.color: Theme.text
                                border.width: 2
                                visible: win.zone === "accents" && win.accentAt === chip.index
                            }
                            Rectangle {
                                anchors.fill: parent
                                color: chip.modelData.color === "" ? (win.current.colors ? win.current.colors.accent : Theme.accent) : (Theme.dark ? chip.modelData.color : chip.modelData.light)
                                border.color: chip.on ? Theme.text : Theme.border
                                border.width: chip.on ? 2 : 1
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    win.zone = "accents";
                                    win.accentAt = chip.index;
                                    Themes.chooseAccent(win.current.name, chip.modelData.id);
                                }
                            }
                        }
                    }
                    Item {
                        width: 18
                        height: 30
                    }
                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10
                        Toggle {
                            anchors.verticalCenter: parent.verticalCenter
                            on: Appearance.choice.by_hour === true
                            label: "By hour"
                            onToggled: Themes.toggleByHour()
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "By hour"
                            color: Theme.text
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Porcelain from " + (Appearance.choice.day_from || "07:00") + ", Night from " + (Appearance.choice.night_from || "19:00")
                            small: true
                            color: Theme.muted
                        }
                    }
                }

                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 8
                    visible: Appearance.error !== ""
                    text: Appearance.error
                    color: Theme.danger
                    small: true
                }

                // The keys, quietly.
                Row {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 34
                    spacing: 18
                    Repeater {
                        model: [["←→", "Try on"], ["Enter", "Keep"], ["Tab", "Accent"], ["B", "By hour"], ["Esc", "Put back"]]
                        Row {
                            required property var modelData
                            spacing: 5
                            Label {
                                text: modelData[0]
                                small: true
                                font.weight: Font.DemiBold
                                color: Theme.subtext
                            }
                            Label {
                                text: modelData[1]
                                small: true
                                color: Theme.muted
                            }
                        }
                    }
                }

                // Your own (ADR 0252): one command starts one, and it
                // shows here at once.
                Label {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: 10
                    text: "Make your own: simurvan theme new <name>"
                    small: true
                    color: Theme.muted
                }
            }
        }
    }
}
