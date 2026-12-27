import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "../services/MenuText.js" as MenuText

// Appearance, inside the Simurvan menu (proposal for ADR 0195): the menu's
// card turns into it (the menu's "Appearance", or typing a setting's name),
// Esc goes back to the search. A small live picture of the desktop on top
// shows every choice before it is kept.
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back
    // How far the card's page has scrolled (Launcher sets it), and how
    // much of the card's top the pinned picture takes, so a focused row is
    // never revealed behind it.
    property real viewTop: 0
    readonly property real pinnedHeight: shot.y > shotSlot.y ? shot.height + 12 : 0
    // Tab from the page itself walks into its controls, Shift+Tab out to
    // the menu's tabs: the window alone would start again from its first
    // control (ADR 0255).
    Keys.onPressed: event => {
        // Backspace goes back to the menu, one level (ADR 0342); a field
        // with words keeps it for erasing.
        if (event.key === Qt.Key_Backspace && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            const f = root.Window.activeFocusItem;
            if (f && f.cursorPosition !== undefined && f.text !== "")
                return;
            Ui.keysShown = true;
            root.back();
            event.accepted = true;
            return;
        }
        if ((event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab) || (event.modifiers & (Qt.ControlModifier | Qt.AltModifier)) || root.Window.activeFocusItem !== root)
            return;
        Ui.keysShown = true;
        const next = root.nextItemInFocusChain(event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier));
        if (next)
            next.forceActiveFocus();
        event.accepted = true;
    }

    // The choices, as `simurvan appearance` keeps them (services/Appearance).
    readonly property var ch: Appearance.choice
    readonly property string theme: ch.theme
    readonly property bool byHour: ch.by_hour
    readonly property string accent: ch.accent
    readonly property int border: ch.border
    readonly property int gaps: ch.gaps
    readonly property string text: ch.text
    readonly property string edge: ch.edge || "hairline"
    readonly property string wallpaper: ch.wallpaper === "" ? "colour" : "picture"
    // Picture…: the next picture each time (Pictures/Wallpapers, Pictures,
    // the system's own), the theme's colour when there is none.
    function nextPicture() {
        const ps = Appearance.pictures;
        if (ps.length === 0) { Appearance.error = "No pictures in Pictures or Pictures/Wallpapers"; return; }
        const i = ps.indexOf(ch.wallpaper);
        Appearance.set({ wallpaper: ps[(i + 1) % ps.length] });
    }

    // The picture and the theme's colours are the theme in use (the
    // Themes room, ADR 0251, chooses it); the page draws its choices on them.
    readonly property var t: ({ base: Theme.base, surface: Theme.surface, raised: Theme.raised, border: Theme.border, text: Theme.text, wallpaper: Theme.wallpaper })
    readonly property color ink: Theme.accent

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        // Back to the search, the title, the key that reaches it.
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton { name: "chevron-left"; size: 18; label: "Back to the menu"; tabStop: true; onClicked: root.back() }
            Label { text: "Appearance"; font.pixelSize: 16; strong: true }
            Label { text: "in the Simurvan menu · SUPER+Space, then type"; small: true; color: Theme.muted; Layout.fillWidth: true }
        }

        // The live picture's place; the picture itself stays in view
        // while the page scrolls (below).
        Item {
            id: shotSlot
            Layout.fillWidth: true
            Layout.preferredHeight: 150
        }

        // The theme, its accent and By hour live in the Themes room (ADR
        // 0251), where each is tried on the whole desktop first.
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Label { text: "Theme"; strong: true }
                Label {
                    Layout.fillWidth: true
                    text: (root.byHour ? "By hour" : MenuText.themeName(root.theme)) + " · chosen in the Themes room, SUPER+SHIFT+T"
                    small: true
                    color: Theme.muted
                }
            }
            Button {
                text: "Open Themes"
                label: "Open the Themes room (SUPER+SHIFT+T)"
                onClicked: Ui.themes()
            }
        }

        // Open apps: their border and the gaps between them. Corners stay square.
        RowLayout {
            Layout.fillWidth: true
            spacing: 16
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                SectionTitle { Layout.fillWidth: true; text: "Window border"; note: root.border + " px" }
                Segmented {
                    Layout.fillWidth: true
                    label: "Window border"
                    options: [{ id: "1", label: "1" }, { id: "2", label: "2" }, { id: "3", label: "3" }]
                    current: String(root.border)
                    onChosen: id => Appearance.set({ border: parseInt(id) })
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                SectionTitle { Layout.fillWidth: true; text: "Gaps"; note: root.gaps + " px" }
                Segmented {
                    Layout.fillWidth: true
                    label: "Gaps"
                    options: [{ id: "0", label: "0" }, { id: "4", label: "4" }, { id: "6", label: "6" }, { id: "12", label: "12" }]
                    current: String(root.gaps)
                    onChosen: id => Appearance.set({ gaps: parseInt(id) })
                }
            }
        }

        // The menu's and panels' edge (ADR 0249): the theme's hairline, or
        // drawn like the windows' border, the accent at its width.
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6
            SectionTitle { Layout.fillWidth: true; text: "Menu and panel edge"; note: root.edge === "window" ? root.border + " px, like windows" : "Hairline" }
            Segmented {
                Layout.fillWidth: true
                label: "Menu and panel edge"
                options: [{ id: "hairline", label: "Hairline" }, { id: "window", label: "Like windows" }]
                current: root.edge
                onChosen: id => Appearance.set({ edge: id })
            }
        }

        // Text size and wallpaper.
        RowLayout {
            Layout.fillWidth: true
            spacing: 16
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                SectionTitle { Layout.fillWidth: true; text: "Text" }
                Segmented {
                    Layout.fillWidth: true
                    label: "Text size"
                    options: [{ id: "small", label: "Small" }, { id: "normal", label: "Normal" }, { id: "large", label: "Large" }]
                    current: root.text
                    onChosen: id => Appearance.set({ text: id })
                }
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 6
                SectionTitle { Layout.fillWidth: true; text: "Wallpaper" }
                Segmented {
                    Layout.fillWidth: true
                    label: "Wallpaper"
                    options: [{ id: "colour", label: root.t.wallpaper ? "The theme\u2019s" : "Theme colour" }, { id: "picture", label: "Picture…" }]
                    current: root.wallpaper
                    onChosen: id => id === "colour" ? Appearance.set({ wallpaper: "" }) : root.nextPicture()
                }
            }
        }

        Label {
            Layout.fillWidth: true
            visible: Appearance.error !== ""
            text: Appearance.error
            color: Theme.danger
            small: true
        }

        KeyHints {
            Layout.fillWidth: true
            hints: [["Tab", "Next"], ["←→", "Choose"], ["Enter", "Keep"], ["Backspace", "Back"], ["Esc", "Close"]]
        }
    }

    // Under the pinned picture, the card's own colour, so rows scrolling
    // beneath it never show through the gap below it.
    Rectangle {
        visible: shot.y > shotSlot.y
        x: -2
        y: shot.y - 24
        z: 1
        width: col.width + 4
        height: shot.height + 24 + 12
        color: Theme.surface
        // The rows scrolled beneath the pinned picture take no click or
        // hover through it; the wheel still scrolls the page.
        MouseArea {
            id: pinnedBlocker
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            hoverEnabled: true
            preventStealing: true
        }
    }
    // The live picture: a small desktop with the bar, two open apps and a
    // panel.
    Rectangle {
        id: shot
        width: col.width
        height: 150
        // Pinned to the top of the card once the page scrolls past it, so
        // every choice below shows here as it is made (Saman, 2026-12-20).
        y: Math.max(shotSlot.y, root.viewTop)
        z: 2
        color: root.wallpaper === "colour" ? root.t.base : Qt.darker(root.t.base, 1.1)
        border.color: Theme.border
        border.width: Theme.borderWidth
        clip: true
        readonly property real k: 0.5
        // The picture the desktop will show: the chosen one, else the
        // theme's own (ADR 0231); the colour when there is none.
        Image {
            anchors.fill: parent
            anchors.margins: shot.border.width
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize.height: 150
            visible: status === Image.Ready
            source: root.wallpaper === "picture" ? "file://" + root.ch.wallpaper
                  : root.t.wallpaper ? "file://" + root.t.wallpaper : ""
        }
        // Two apps, side by side, with the gaps and the border chosen.
        Repeater {
            model: 2
            Rectangle {
                required property int index
                readonly property real g: root.gaps * shot.k * 1.6
                x: g + index * ((shot.width - 3 * g) / 2 + g)
                y: g
                width: (shot.width - 3 * g) / 2
                height: shot.height - 22 - 2 * g
                color: root.t.surface
                border.color: index === 0 ? root.ink : root.t.border
                border.width: root.border
                Column {
                    x: 10; y: 10
                    spacing: 6
                    Repeater {
                        model: 4
                        Rectangle {
                            required property int index
                            width: [90, 140, 70, 110][index] * (root.text === "large" ? 1.15 : root.text === "small" ? 0.85 : 1)
                            height: root.text === "large" ? 7 : root.text === "small" ? 4 : 5
                            color: index === 0 ? root.t.text : root.t.raised
                        }
                    }
                }
            }
        }
        // A panel open from the bar, edged as chosen (ADR 0249): like
        // the windows (the accent at the window border's width) or the
        // theme's hairline, so the choice shows here before it is kept.
        Rectangle {
            id: panelShot
            readonly property bool likeWindows: root.edge === "window"
            width: 112
            height: 66
            x: shot.width - width - 10
            y: shot.height - 20 - height - 6
            color: root.t.surface
            border.color: likeWindows ? root.ink : root.t.border
            border.width: likeWindows ? root.border : 1
            Column {
                x: 10; y: 10
                spacing: 7
                Rectangle { width: 54; height: 5; color: root.t.text }
                Rectangle { width: 86; height: 4; color: root.t.raised }
                Row {
                    spacing: 0
                    Rectangle { width: 52; height: 4; color: root.ink }
                    Rectangle { width: 40; height: 4; color: root.t.raised }
                }
            }
        }
        // The bar.
        Rectangle {
            y: shot.height - height - shot.border.width
            x: shot.border.width
            width: shot.width - 2 * shot.border.width
            height: 20
            color: root.t.surface
            Rectangle { width: parent.width; height: 1; color: root.t.border }
            Rectangle { width: 20; height: 20; color: root.ink }
            Row {
                x: 28; anchors.verticalCenter: parent.verticalCenter; spacing: 4
                Repeater { model: 5; Rectangle { required property int index; width: 8; height: 8; color: index === 0 ? root.ink : "transparent"; border.color: root.t.border; border.width: 1 } }
            }
            Rectangle { anchors.centerIn: parent; width: 36; height: 5; color: root.t.text }
        }
    }
}
