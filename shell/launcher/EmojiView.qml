import QtQuick
import Quickshell
import qs.services
import qs.components
import "../services/EmojiLogic.js" as Logic

// The Emoji tab of the menu (ADR 0330), its own page like Clipboard: a
// search, a quiet row of the groups, the emoji large in a calm grid, and
// one line for the one chosen. SUPER+. opens it.
//
// The search finds an emoji by its English name and by the words for it in
// English and in the languages of your keyboard layouts; the line under
// the grid says the word it was found by. The dot in the search is the skin
// tone (Ctrl+1 to Ctrl+6), one for every hand and face that has tones.
//
// Enter types the one chosen into the window in front; Shift+Enter copies
// it; a click types it.
FocusScope {
    id: root
    signal back
    // The room the card gives the page.
    property real avail: 540
    implicitHeight: root.avail

    readonly property int cols: 10
    readonly property real cell: Math.floor(width / root.cols)
    readonly property string words: field.text.trim()
    readonly property var made: Logic.rows(Emoji.items, Emoji.groups, Emoji.recent, root.words, root.cols)
    readonly property var rows: root.made.rows
    // The cell chosen, { row, col }.
    property var at: null
    readonly property var cur: root.at && root.rows[root.at.row] && root.rows[root.at.row].cells ? root.rows[root.at.row].cells[root.at.col] || null : null
    // The tones open in the search.
    property bool tones: false

    Component.onCompleted: Emoji.ensure()
    // The emoji chosen, kept by itself: the rows change under it.
    property var chosen: null
    onAtChanged: root.chosen = root.cur ? root.cur.item : null
    // What the rows were made for last: the words and the list.
    property string seenWords: ""
    property var seenItems: null
    // A search, or a new list: the first emoji is chosen and in view. Only
    // what was used lately changed (a copy): the same emoji stays chosen
    // and the grid stays where it was (review on #389).
    onRowsChanged: {
        const same = root.words === root.seenWords && Emoji.items === root.seenItems;
        root.seenWords = root.words;
        root.seenItems = Emoji.items;
        const kept = same ? Logic.keep(root.rows, root.chosen, root.at ? root.at.row : 0) : null;
        if (kept) {
            const y = list.contentY;
            root.at = kept;
            Qt.callLater(() => {
                list.contentY = y;
                list.positionViewAtIndex(kept.row, ListView.Contain);
            });
            return;
        }
        root.at = Logic.firstCell(root.rows, 0, 1);
        list.positionViewAtBeginning();
    }

    function focusField() {
        field.input.forceActiveFocus();
    }
    function move(dx, dy) {
        root.at = Logic.step(root.rows, root.at, dx, dy);
        if (root.at)
            list.positionViewAtIndex(root.at.row, ListView.Contain);
    }
    // The group in view, for the strip: the last head at or above the top.
    readonly property var inView: {
        const top = list.indexAt(0, list.contentY + 4);
        let g = -2;
        for (let i = Math.max(0, top); i >= 0; i--)
            if (root.rows[i] && root.rows[i].head !== undefined) {
                g = root.rows[i].g;
                break;
            }
        return g;
    }
    function jump(g) {
        const r = root.made.starts[g];
        if (r === undefined)
            return;
        list.positionViewAtIndex(r, ListView.Beginning);
        root.at = Logic.firstCell(root.rows, r, 1);
    }
    // The group strip's order: used lately (when any), then the groups.
    readonly property var strip: (root.made.starts.recent !== undefined ? ["recent"] : []).concat(Emoji.groups.map((g, i) => i))
    function stepGroup(d) {
        const at = Math.max(0, root.strip.indexOf(root.inView));
        const next = root.strip[Math.min(root.strip.length - 1, Math.max(0, at + d))];
        if (next !== undefined)
            root.jump(next);
    }

    // Left and Right with words selected, or with Shift, are the search's
    // own (review on #389).
    function keys(event) {
        const shift = event.modifiers & Qt.ShiftModifier;
        const ctrl = event.modifiers & Qt.ControlModifier;
        Ui.keysShown = true;
        if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_6) {
            Emoji.setTone(event.key - Qt.Key_1);
        } else if (ctrl && event.key === Qt.Key_Left) {
            root.stepGroup(-1);
        } else if (ctrl && event.key === Qt.Key_Right) {
            root.stepGroup(1);
        } else if (event.key === Qt.Key_Left && field.input.cursorPosition === 0 && !shift && field.input.selectedText === "") {
            root.move(-1, 0);
        } else if (event.key === Qt.Key_Right && field.input.cursorPosition === field.text.length && !shift && field.input.selectedText === "") {
            root.move(1, 0);
        } else if (event.key === Qt.Key_Up) {
            root.move(0, -1);
        } else if (event.key === Qt.Key_Down) {
            root.move(0, 1);
        } else if (event.key === Qt.Key_PageUp) {
            root.move(0, -8);
        } else if (event.key === Qt.Key_PageDown) {
            root.move(0, 8);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (!root.cur)
                return;
            if (shift)
                Emoji.copy(root.cur.item);
            else
                Emoji.type(root.cur.item);
        } else if (event.key === Qt.Key_Escape) {
            // The tones open over it go first; else Esc closes (ADR 0342).
            if (root.tones)
                root.tones = false;
            else
                Ui.launcherOpen = false;
        } else if (event.key === Qt.Key_Backspace && field.text === "") {
            root.back();
        } else
            return;
        event.accepted = true;
    }
    Keys.onPressed: event => {
        root.keys(event);
        if (!event.accepted && event.text !== "" && event.text.charCodeAt(0) >= 32 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            root.focusField();
            field.input.insert(field.input.cursorPosition, event.text);
            event.accepted = true;
        }
    }

    // ---- The search, and the skin tone in it.
    readonly property var toneColors: ["#F5C84C", "#F7D7BA", "#E5B98F", "#C38D5E", "#94603D", "#5C3B28"]
    Field {
        id: field
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        implicitHeight: 46
        radius: height / 2
        placeholder: "Search emoji"
        endInset: toneRow.width + 16
        input.Keys.priority: Keys.BeforeItem
        input.Keys.onPressed: event => root.keys(event)
        Row {
            id: toneRow
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            spacing: 6
            Repeater {
                // Closed, the tone chosen alone; open, all six.
                model: root.tones ? [0, 1, 2, 3, 4, 5] : [Emoji.tone]
                Rectangle {
                    id: dot
                    required property var modelData
                    readonly property bool on: dot.modelData === Emoji.tone
                    anchors.verticalCenter: parent.verticalCenter
                    width: 18
                    height: 18
                    radius: width / 2
                    color: root.toneColors[dot.modelData]
                    border.width: root.tones && dot.on ? 2 : 1
                    border.color: root.tones && dot.on ? Theme.text : Qt.alpha(Theme.text, 0.18)
                    Accessible.role: Accessible.Button
                    Accessible.name: root.tones ? "Skin tone " + (dot.modelData + 1) : "Skin tone"
                    Accessible.onPressAction: dotMouse.clicked(null)
                    MouseArea {
                        id: dotMouse
                        anchors.fill: parent
                        anchors.margins: -4
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.tones)
                                Emoji.setTone(dot.modelData);
                            root.tones = !root.tones;
                            root.focusField();
                        }
                    }
                }
            }
        }
    }

    // ---- The groups, quiet: each its own first emoji, faint until it is
    // the one in view.
    Row {
        id: strip
        anchors.top: field.bottom
        anchors.topMargin: 14
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: 2
        visible: root.words === "" && Emoji.status === "ready"
        height: visible ? 36 : 0
        Repeater {
            model: root.strip
            Item {
                id: tab
                required property var modelData
                readonly property bool on: root.inView === tab.modelData
                width: 40
                height: 36
                Accessible.role: Accessible.Button
                Accessible.name: tab.modelData === "recent" ? "Used lately" : Emoji.groups[tab.modelData].name
                Accessible.onPressAction: root.jump(tab.modelData)
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    width: tab.on ? 16 : 0
                    height: 2
                    radius: height / 2
                    color: Theme.accent
                    Behavior on width {
                        enabled: !Theme.reducedMotion
                        NumberAnimation {
                            duration: 140
                        }
                    }
                }
                Icon {
                    visible: tab.modelData === "recent"
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -2
                    name: "clock"
                    size: 17
                    color: tab.on ? Theme.text : Theme.muted
                }
                Text {
                    visible: tab.modelData !== "recent"
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -2
                    text: tab.modelData === "recent" ? "" : Logic.groupIcon(Emoji.groups[tab.modelData])
                    font.family: "Noto Color Emoji"
                    font.pixelSize: 18
                    opacity: tab.on || tabMouse.containsMouse ? 1 : 0.45
                }
                MouseArea {
                    id: tabMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.jump(tab.modelData);
                        root.focusField();
                    }
                }
            }
        }
    }

    // ---- The emoji.
    ListView {
        id: list
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: strip.bottom
        anchors.topMargin: root.words === "" ? 6 : 14
        anchors.bottom: line.top
        anchors.bottomMargin: 10
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.rows
        cacheBuffer: 400
        delegate: Item {
            id: row
            required property var modelData
            required property int index
            width: list.width
            height: row.modelData.cells ? Math.round(root.cell * 0.8) : 34
            Label {
                visible: !row.modelData.cells
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 8
                x: 10
                text: row.modelData.head || ""
                small: true
                font.weight: Font.DemiBold
                color: Theme.muted
            }
            Repeater {
                model: row.modelData.cells || []
                Item {
                    id: c
                    required property var modelData
                    required property int index
                    readonly property bool on: !!root.at && root.at.row === row.index && root.at.col === c.index
                    x: c.index * root.cell
                    width: root.cell
                    height: row.height
                    Rectangle {
                        anchors.centerIn: parent
                        width: Math.min(parent.width, parent.height) - 6
                        height: width
                        radius: Theme.radiusSmall
                        color: c.on ? Theme.cursorFill : (cellMouse.containsMouse ? Theme.glassHover : "transparent")
                        border.width: c.on ? 1 : 0
                        border.color: Theme.cursorEdge
                    }
                    Text {
                        anchors.centerIn: parent
                        text: Logic.shown(c.modelData.item, Emoji.tone)
                        font.family: "Noto Color Emoji"
                        font.pixelSize: Math.round(root.cell * 0.42)
                        scale: cellMouse.containsMouse && !Theme.reducedMotion ? 1.12 : 1
                        Behavior on scale {
                            enabled: !Theme.reducedMotion
                            NumberAnimation {
                                duration: 110
                            }
                        }
                    }
                    MouseArea {
                        id: cellMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: root.at = {
                            row: row.index,
                            col: c.index
                        }
                        onClicked: Emoji.type(c.modelData.item)
                    }
                }
            }
        }
    }

    // Reading, missing, or nothing found.
    Column {
        anchors.centerIn: list
        visible: root.rows.length === 0
        spacing: 8
        Icon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "smile"
            size: 28
            color: Theme.muted
        }
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: Emoji.status === "missing" ? "The emoji list is not installed (unicode-emoji)" : Emoji.status === "" ? "Reading the emoji\u2026" : "No emoji for \u201c" + root.words + "\u201d"
            color: Theme.subtext
        }
    }

    // ---- The one chosen, in one line.
    Item {
        id: line
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: hints.top
        anchors.bottomMargin: 6
        height: 52
        visible: !!root.cur
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: 1
            color: Qt.alpha(Theme.text, 0.07)
        }
        Text {
            id: big
            anchors.left: parent.left
            anchors.leftMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 3
            text: root.cur ? Logic.shown(root.cur.item, Emoji.tone) : ""
            font.family: "Noto Color Emoji"
            font.pixelSize: 30
        }
        Column {
            anchors.left: big.right
            anchors.leftMargin: 14
            anchors.right: copy.left
            anchors.rightMargin: 12
            anchors.verticalCenter: big.verticalCenter
            spacing: 1
            Label {
                width: parent.width
                text: root.cur ? Logic.title(root.cur.item.n) : ""
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            // The word it was found by, else a few of its words.
            Label {
                width: parent.width
                visible: text !== ""
                // The word isolated, so a right-to-left word sits in its quotes.
                text: !root.cur ? "" : root.cur.word !== "" ? "\u201c\u2068" + root.cur.word + "\u2069\u201d" : root.cur.item.k.slice(0, 4).join(", ")
                horizontalAlignment: Text.AlignLeft
                small: true
                color: Theme.muted
                elide: Text.ElideRight
            }
        }
        Button {
            id: copy
            anchors.right: parent.right
            anchors.verticalCenter: big.verticalCenter
            text: "Copy"
            onClicked: {
                Emoji.copy(root.cur.item);
                root.focusField();
            }
        }
    }

    KeyHints {
        id: hints
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: true
        hints: [["Enter", "Type it"], ["Shift+Enter", "Copy"], ["Ctrl+\u2190\u2192", "Group"], ["Ctrl+1\u20136", "Skin tone"]]
    }
}
