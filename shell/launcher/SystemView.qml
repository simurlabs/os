import QtQuick
import qs.services
import qs.components

// System, the menu's settings tab (ADR 0340): every setting in five calm
// sections, four to a line, each a tile with its icon, its name, a word
// on how it stands now when the shell knows it, and a chevron when it
// opens a page of the menu. The arrows move in the grid the way it is
// drawn (Up and Down keep the column; the ends meet), Enter or Space
// opens. Typing goes to the search, which finds every setting.
FocusScope {
    id: root
    signal back
    // Words typed: the menu searches them among the settings.
    signal search(string words)
    implicitHeight: col.implicitHeight

    readonly property int cols: 4
    function cap(s) {
        return s ? s.charAt(0).toUpperCase() + s.slice(1) : "";
    }
    readonly property string powerWord: Status.powerProfile === "power-saver" ? "Power saver" : Status.powerProfile === "performance" ? "Performance" : Status.powerProfile === "balanced" ? "Balanced" : ""
    readonly property string layoutsWord: Keyboard.layouts.map(l => Keyboard.titleOf(l)).join(", ")

    // Each tile: what it opens (an action of the menu, or `page:` a page
    // inside the card), its title, its icon and its word now.
    readonly property var sections: [
        {
            title: "Connect",
            tiles: [
                {
                    id: "panel:wifi",
                    title: "Wi-Fi",
                    icon: "wifi",
                    note: Status.wifiSsid !== "" ? Status.wifiSsid : ""
                },
                {
                    id: "panel:bluetooth",
                    title: "Bluetooth",
                    icon: "bluetooth",
                    note: ""
                },
                {
                    id: "panel:sound",
                    title: "Sound",
                    icon: "volume",
                    note: ""
                },
                {
                    id: "panel:display",
                    title: "Display",
                    icon: "sun",
                    note: ""
                }
            ]
        },
        {
            title: "Look",
            tiles: [
                {
                    id: "page:bar",
                    title: "Bar",
                    icon: "layout-grid",
                    note: root.cap(Ui.barEdge)
                },
                {
                    id: "menu:appearance",
                    title: "Appearance",
                    icon: "brush",
                    note: ""
                },
                {
                    id: "shell:themes",
                    title: "Themes",
                    icon: "sun-moon",
                    note: root.cap(Appearance.choice.theme)
                }
            ]
        },
        {
            title: "Input and apps",
            tiles: [
                {
                    id: "menu:keyboard",
                    title: "Keyboard",
                    icon: "languages",
                    note: root.layoutsWord
                },
                {
                    id: "menu:defaults",
                    title: "Default apps",
                    icon: "app-window",
                    note: ""
                },
                {
                    id: "panel:keys",
                    title: "Shortcuts",
                    icon: "keyboard",
                    note: ""
                }
            ]
        },
        {
            title: "Every day",
            tiles: [
                {
                    id: "panel:battery",
                    title: "Power",
                    icon: "zap",
                    note: root.powerWord
                },
                {
                    id: "panel:notifications",
                    title: "Notifications",
                    icon: "bell",
                    note: Status.dnd === true ? "Do not disturb" : ""
                },
                {
                    id: "panel:time",
                    title: "Date and time",
                    icon: "globe",
                    note: ""
                },
                {
                    id: "page:syslist:security",
                    title: "Security",
                    icon: "lock",
                    note: "Password"
                }
            ]
        },
        {
            title: "Care",
            tiles: [
                {
                    id: "page:syslist:updates",
                    title: "Updates",
                    icon: "download",
                    note: ""
                },
                {
                    id: "panel:about",
                    title: "About",
                    icon: "info",
                    note: ""
                },
                {
                    id: "page:syslist:fix",
                    title: "Fix a problem",
                    icon: "refresh",
                    note: "Restart a part"
                }
            ]
        }
    ]
    // Every tile in reading order: { s: its section, i: its place }.
    readonly property var flat: {
        const out = [];
        root.sections.forEach((s, si) => s.tiles.forEach((t, ti) => out.push({
                    s: si,
                    i: ti
                })));
        return out;
    }
    property int at: 0
    // The column Up and Down hold to, through shorter lines, until Left
    // or Right moves.
    property int keepCol: -1

    function indexOf(si, ti) {
        return root.flat.findIndex(f => f.s === si && f.i === ti);
    }
    // Up and Down: the same column in the line above or below, the last
    // tile of a shorter line (the column kept for the next line); the top
    // goes round to the bottom and back.
    function vertical(d) {
        const f = root.flat[root.at];
        const per = root.cols;
        const n = root.sections[f.s].tiles.length;
        const line = Math.floor(f.i / per);
        if (root.keepCol < 0)
            root.keepCol = f.i % per;
        const want = root.keepCol;
        const lines = Math.ceil(n / per);
        if (line + d >= 0 && line + d < lines) {
            root.at = root.indexOf(f.s, Math.min(n - 1, (line + d) * per + want));
            return;
        }
        const s = (f.s + d + root.sections.length) % root.sections.length;
        const m = root.sections[s].tiles.length;
        const target = d > 0 ? want : (Math.ceil(m / per) - 1) * per + want;
        root.at = root.indexOf(s, Math.min(m - 1, target));
    }
    function horizontal(d) {
        root.keepCol = -1;
        root.at = (root.at + d + root.flat.length) % root.flat.length;
    }
    function open(id) {
        if (id.startsWith("page:"))
            Ui.menuPage = id.slice(5);
        else
            Menu.openId(id);
    }
    function openAt() {
        const f = root.flat[root.at];
        root.open(root.sections[f.s].tiles[f.i].id);
    }
    function focusField() {
        field.input.forceActiveFocus();
    }

    // The grid's keys, from the grid and from the empty search: the
    // arrows move, Enter or Space opens, Esc closes the menu, Backspace
    // goes back (ADR 0342).
    function keys(event, fromField) {
        Ui.keysShown = true;
        const k = event.key;
        // The arrows as drawn: in a right-to-left menu the lines mirror.
        const fwd = Ui.rightToLeft ? -1 : 1;
        if (fromField && field.text !== "" && k !== Qt.Key_Escape && k !== Qt.Key_Down && k !== Qt.Key_Up)
            return;
        if (k === Qt.Key_Left)
            root.horizontal(-fwd);
        else if (k === Qt.Key_Right)
            root.horizontal(fwd);
        else if (k === Qt.Key_Up)
            root.vertical(-1);
        else if (k === Qt.Key_Down)
            root.vertical(1);
        else if (k === Qt.Key_Return || k === Qt.Key_Enter || (!fromField && k === Qt.Key_Space))
            root.openAt();
        else if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Backspace && field.text === "")
            root.back();
        else
            return;
        event.accepted = true;
    }
    Keys.onPressed: event => {
        root.keys(event, false);
        // A key that types goes to the search.
        if (!event.accepted && event.text !== "" && event.text.charCodeAt(0) >= 32 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            root.focusField();
            field.input.insert(field.input.cursorPosition, event.text);
            event.accepted = true;
        }
    }

    Column {
        id: col
        width: parent.width
        spacing: 14
        // The search: the words go to the menu's search among the settings.
        Field {
            id: field
            width: col.width
            placeholder: "Search settings"
            input.Keys.onPressed: event => root.keys(event, true)
            onTextChanged: if (text !== "")
                root.search(text)
        }
        Repeater {
            model: root.sections
            Column {
                id: section
                required property var modelData
                required property int index
                width: col.width
                spacing: 8
                Label {
                    text: section.modelData.title
                    small: true
                    strong: true
                    color: Theme.muted
                    leftPadding: 4
                }
                Grid {
                    id: grid
                    columns: root.cols
                    spacing: 8
                    readonly property real tileWidth: Math.floor((col.width - spacing * (root.cols - 1)) / root.cols)
                    Repeater {
                        model: section.modelData.tiles
                        Rectangle {
                            id: tile
                            required property var modelData
                            required property int index
                            readonly property bool chosen: Ui.keysShown && root.flat[root.at] !== undefined && root.flat[root.at].s === section.index && root.flat[root.at].i === tile.index
                            readonly property bool page: tile.modelData.id.startsWith("page:") || tile.modelData.id.startsWith("menu:")
                            width: grid.tileWidth
                            height: 54
                            radius: Theme.radiusInner
                            color: tile.chosen ? Theme.accentSoft : mouse.containsMouse ? Qt.alpha(Theme.raised, 0.9) : Qt.alpha(Theme.raised, 0.45)
                            border.width: 1
                            border.color: tile.chosen ? Qt.alpha(Theme.accent, 0.55) : "transparent"
                            Behavior on color {
                                ColorAnimation {
                                    duration: Theme.motionFast
                                }
                            }
                            Accessible.role: Accessible.Button
                            Accessible.name: tile.modelData.title + (tile.modelData.note !== "" ? ", " + tile.modelData.note : "")
                            Accessible.onPressAction: root.open(tile.modelData.id)
                            Rectangle {
                                id: chip
                                anchors.left: parent.left
                                anchors.leftMargin: 12
                                anchors.verticalCenter: parent.verticalCenter
                                width: 32
                                height: 32
                                radius: Theme.radiusSmall
                                color: tile.chosen ? Theme.accent : Qt.alpha(Theme.text, 0.06)
                                Icon {
                                    anchors.centerIn: parent
                                    name: tile.modelData.icon
                                    size: 17
                                    color: tile.chosen ? Theme.accentInk : Theme.subtext
                                }
                            }
                            Column {
                                anchors.left: chip.right
                                anchors.leftMargin: 11
                                anchors.right: chevron.visible ? chevron.left : parent.right
                                anchors.rightMargin: 8
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 1
                                Label {
                                    width: parent.width
                                    text: tile.modelData.title
                                    strong: tile.chosen
                                    color: Theme.text
                                    elide: Text.ElideRight
                                }
                                Label {
                                    width: parent.width
                                    visible: text !== ""
                                    text: tile.modelData.note
                                    small: true
                                    color: Theme.muted
                                    elide: Text.ElideRight
                                }
                            }
                            // A page of the menu opens behind it (its own, or Appearance, Keyboard,
                            // Default apps).
                            Icon {
                                id: chevron
                                visible: tile.page
                                anchors.right: parent.right
                                anchors.rightMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                name: Ui.rightToLeft ? "chevron-left" : "chevron-right"
                                size: 15
                                color: tile.chosen ? Theme.accent : Theme.muted
                            }
                            MouseArea {
                                id: mouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.keepCol = -1;
                                    root.at = root.indexOf(section.index, tile.index);
                                    root.open(tile.modelData.id);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
