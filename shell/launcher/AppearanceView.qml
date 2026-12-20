import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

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

    readonly property var themes: [
        { id: "night", title: "Night", note: "Night, saffron", base: "#14171D", surface: "#1A1D24", raised: "#222630", border: "#323745", text: "#ECE6D8", accent: "#D9B66C" },
        { id: "porcelain", title: "Porcelain", note: "Light, cobalt", base: "#F6F3EC", surface: "#FFFDF8", raised: "#ECEFF5", border: "#D6DCE8", text: "#13203F", accent: "#1D44C2" },
        { id: "lapis", title: "Lapis", note: "Dark, lapis", base: "#0C1430", surface: "#131D3F", raised: "#1B2752", border: "#2B3B6E", text: "#EEF1F8", accent: "#86A8FF" },
        { id: "soar", title: "Soar", note: "Dusk, Simurgh's gold", wallpaper: true, base: "#17152A", surface: "#1D1B33", raised: "#26233F", border: "#39355A", text: "#F1E8E4", accent: "#F4B987" },
        { id: "calm", title: "Calm", note: "Quiet dusk, apricot", wallpaper: true, base: "#181A26", surface: "#1E202E", raised: "#262938", border: "#363A4E", text: "#E7E2E0", accent: "#E8B79A" },
        { id: "sunrise", title: "Sunrise", note: "Sea-teal, honey", wallpaper: true, base: "#0F1C20", surface: "#142429", raised: "#1B2E34", border: "#2A444C", text: "#EEF2EC", accent: "#EED79A" },
        { id: "lagoon", title: "Lagoon", note: "Lagoon, sun gold", wallpaper: true, base: "#0C1A1D", surface: "#112226", raised: "#182C31", border: "#264248", text: "#F6EFE2", accent: "#F0B25E" },
        { id: "valley", title: "Valley", note: "Night-blue, meadow", wallpaper: true, base: "#101726", surface: "#151E30", raised: "#1D273C", border: "#2C3A56", text: "#EEF1F6", accent: "#7FB3F0" },
        { id: "dawn", title: "Dawn", note: "Light, pearl dawn", wallpaper: true, base: "#FBF7F3", surface: "#F7F1ED", raised: "#F2EBE6", border: "#D9CCC6", text: "#2A2F45", accent: "#365E92" },
        { id: "sunset", title: "Sunset", note: "Ember dusk, coral", wallpaper: true, base: "#1A1216", surface: "#21171C", raised: "#2A1E24", border: "#3F2D35", text: "#F7EBE4", accent: "#F5BC7A" }
    ]
    readonly property var accents: [
        { id: "theme", title: "The theme's", color: "" },
        { id: "saffron", title: "Saffron", color: "#D9B66C", light: "#8A6414" },
        { id: "teal", title: "Teal", color: "#5FC4B8", light: "#0A6E6D" },
        { id: "pomegranate", title: "Pomegranate", color: "#EE7B6E", light: "#B23A2E" },
        { id: "pistachio", title: "Pistachio", color: "#A3C76F", light: "#4E6E1C" },
        { id: "rose", title: "Rose", color: "#E595B3", light: "#A33A64" },
        { id: "lapis", title: "Lapis", color: "#86A8FF", light: "#1D44C2" }
    ]
    readonly property var t: themes.find(x => x.id === theme) || themes[0]
    readonly property color ink: {
        const a = accents.find(x => x.id === accent);
        // The same pair the backend puts on (appearance_panel.rs ACCENTS).
        return a && a.color !== "" ? (root.theme === "porcelain" ? a.light : a.color) : t.accent;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        // Back to the search, the title, the key that reaches it.
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton { name: "chevron-left"; size: 18; label: "Back to the menu"; onClicked: root.back() }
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

        // Theme: the ten squares and By hour, four to a row.
        SectionTitle { Layout.fillWidth: true; text: "Theme" }
        GridLayout {
            Layout.fillWidth: true
            columns: 4
            columnSpacing: 8
            rowSpacing: 8
            Repeater {
                model: root.themes
                Swatch {
                    required property var modelData
                    Layout.fillWidth: true
                    chosen: !root.byHour && root.theme === modelData.id
                    title: modelData.title
                    note: modelData.note
                    fill: modelData.base
                    card: modelData.surface
                    mark: modelData.accent
                    onPicked: Appearance.set({ by_hour: false, theme: modelData.id })
                }
            }
            Swatch {
                Layout.fillWidth: true
                chosen: root.byHour
                title: "By hour"
                note: "Porcelain " + root.ch.day_from + ", Night " + root.ch.night_from
                fill: "#F6F3EC"
                card: "#14171D"
                mark: "#D9B66C"
                split: true
                onPicked: Appearance.set({ by_hour: true })
            }
        }

        // Accent: the theme's own, or one of six.
        SectionTitle { Layout.fillWidth: true; text: "Accent"; note: (root.accents.find(x => x.id === root.accent) || {}).title || "" }
        Row {
            Layout.fillWidth: true
            spacing: 6
            Repeater {
                model: root.accents
                Rectangle {
                    required property var modelData
                    width: 34; height: 34
                    color: "transparent"
                    border.color: root.accent === modelData.id ? Theme.text : Theme.border
                    border.width: root.accent === modelData.id ? 2 : Theme.borderWidth
                    activeFocusOnTab: true
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: "Accent: " + modelData.title
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 6
                        color: modelData.color !== "" ? modelData.color : root.t.accent
                        Rectangle { visible: modelData.id === "theme"; anchors.fill: parent; anchors.margins: 6; color: root.t.surface }
                    }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Appearance.set({ accent: modelData.id }) }
                    Keys.onSpacePressed: Appearance.set({ accent: modelData.id })
                    FocusRing {}
                }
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
            hints: [["Tab", "Next"], ["←→", "Choose"], ["Enter", "Keep"], ["Esc", "Back"]]
        }
    }

    component Swatch: Rectangle {
        id: sw
        property bool chosen: false
        property string title: ""
        property string note: ""
        property color fill
        property color card
        property color mark
        property bool split: false
        signal picked
        implicitHeight: 86
        color: sw.chosen ? Theme.accentSoft : "transparent"
        border.color: sw.chosen ? Theme.accent : Theme.border
        border.width: sw.chosen ? 2 : Theme.borderWidth
        activeFocusOnTab: true
        Accessible.role: Accessible.RadioButton
        Accessible.name: "Theme: " + title
        Rectangle {
            x: 8; y: 8
            width: parent.width - 16
            height: 40
            color: sw.fill
            Rectangle { visible: sw.split; anchors.right: parent.right; width: parent.width / 2; height: parent.height; color: sw.card }
            Rectangle { visible: !sw.split; x: 8; y: 8; width: parent.width - 16; height: parent.height - 16; color: sw.card }
            Rectangle { x: 8; anchors.bottom: parent.bottom; anchors.bottomMargin: 8; width: 18; height: 4; color: sw.mark }
        }
        Column {
            x: 8; y: 54
            Label { text: sw.title; strong: true; small: true }
            Label { text: sw.note; small: true; color: Theme.muted; font.pixelSize: 10 }
        }
        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: sw.picked() }
        Keys.onSpacePressed: sw.picked()
        FocusRing {}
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
                  : root.t.wallpaper ? "file:///usr/share/simurvan/wallpapers/" + root.t.id + ".jpg" : ""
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
