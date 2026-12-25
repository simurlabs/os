import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "../../services/KeysLogic.js" as KeysLogic

// Every key, in the shell (ADR 0187, made to be learnt in ADR 0229):
// SUPER+/ opens it in the middle of the screen. Answer first: the keys
// used most, in large caps (actions.json top_keys); once a key is asked
// about, the answer takes their place, the chord large and what it does.
// The groups are chips, 1 to 5 (the fifth is the keys inside the menu,
// ADR 0255) and 0 for All, one shown at a time.
// Typing a word finds a key by its name or its keys; a chord the panel
// sees (Ctrl, Alt or Super held) is looked up as the key with SUPER, and
// Tab waits for any one key, so SUPER+E is asked as E. Up and Down move,
// Enter runs the key's own action (Actions.run), the panel closes.
// Hyprland takes every bound SUPER chord before any window sees it: those
// do their work, as always, and are asked without SUPER. Nothing polls.
FocusScope {
    id: root
    property Item first: filter.input
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 780
    // A sheet keeps its own size (ADR 0274).
    readonly property bool sheet: true

    // "" is All; else a key group's id (actions.json key_groups).
    property string group: ""
    // Tab: the next key pressed is the one asked about.
    property bool waiting: false
    // A key was asked about, or the selection moved: the answer shows.
    property bool answered: false
    // A chord asked about that is no action: said as free.
    property var freeChord: []
    property int sel: 0
    readonly property int tileHeight: 84
    readonly property int bandHeight: root.tileHeight * 2 + 10

    readonly property string q: filter.text.trim()
    readonly property var lay: KeysLogic.layout(Actions.keysPanel.actions, Actions.keysPanel.keyGroups, root.group, root.q)
    readonly property var selAction: root.lay.flat.length ? root.lay.flat[Math.min(root.sel, root.lay.flat.length - 1)] : null
    readonly property string mode: root.freeChord.length ? "free" : (root.answered || root.q !== "") && root.selAction ? "answer" : root.q !== "" ? "none" : "top"
    // What Enter just could not run: a key of many (SUPER and an arrow).
    property bool notOne: false

    onQChanged: { root.sel = 0; root.freeChord = []; root.notOne = false; }

    function pickGroup(g) {
        root.group = g;
        filter.text = "";
        root.sel = 0;
        root.freeChord = [];
        root.answered = false;
        root.notOne = false;
    }
    // Ask about a chord: its row selected, in its own group, the answer
    // above; or said free.
    function lookup(chord) {
        root.notOne = false;
        const a = KeysLogic.find(Actions.all, chord);
        filter.text = "";
        if (!a) {
            root.freeChord = chord;
            return;
        }
        root.select(a);
    }
    function select(a) {
        root.freeChord = [];
        filter.text = "";
        root.group = a.keys;
        // By id: a row's model hands the page a copy of the action.
        root.sel = Math.max(0, root.lay.flat.findIndex(x => x.id === a.id));
        root.answered = true;
        root.notOne = false;
    }
    function move(d) {
        if (!root.lay.flat.length) return;
        root.freeChord = [];
        if (root.answered || root.q !== "")
            root.sel = (root.sel + d + root.lay.flat.length) % root.lay.flat.length;
        root.answered = true;
        root.notOne = false;
    }
    function run(a) {
        if (a && !Actions.run(a)) root.notOne = true;
    }

    // Sees each key before the field types it.
    Item {
        id: catcher
        Keys.onPressed: event => {
            const k = event.key;
            const mods = {
                super: (event.modifiers & Qt.MetaModifier) !== 0,
                ctrl: (event.modifiers & Qt.ControlModifier) !== 0,
                alt: (event.modifiers & Qt.AltModifier) !== 0,
                shift: (event.modifiers & Qt.ShiftModifier) !== 0
            };
            if (KeysLogic.onlyModifier(k)) {
                event.accepted = root.waiting;
                return;
            }
            Ui.keysShown = true;
            if (root.waiting) {
                root.waiting = false;
                if (k !== Qt.Key_Escape || mods.ctrl || mods.alt || mods.super)
                    root.lookup(KeysLogic.chordOf(k, event.text, mods, true));
            } else if (KeysLogic.isChord(mods, false)) {
                root.lookup(KeysLogic.chordOf(k, event.text, mods, true));
            } else if (k === Qt.Key_Tab) {
                root.waiting = true;
                root.freeChord = [];
            } else if (k === Qt.Key_Down) {
                root.move(1);
            } else if (k === Qt.Key_Up) {
                root.move(-1);
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
                root.run(root.selAction);
            } else if (k >= Qt.Key_0 && k <= Qt.Key_9 && !mods.shift) {
                const g = KeysLogic.groupOfDigit(Actions.keysPanel.keyGroups, k - Qt.Key_0);
                if (g !== null) root.pickGroup(g);
            } else if (k === Qt.Key_Escape && (filter.text !== "" || root.answered || root.freeChord.length)) {
                root.pickGroup(root.group);
            } else
                return;
            event.accepted = true;
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 14

        PageHeader {
            Layout.fillWidth: true
            title: "Keys"
            onBack: Ui.back()
            // What the symbol on the caps is.
            Row {
                spacing: 8
                KeyChord { anchors.verticalCenter: parent.verticalCenter; keys: ["SUPER"] }
                Label { anchors.verticalCenter: parent.verticalCenter; text: "Super"; color: Theme.subtext }
            }
        }

        // ---- Answer first
        // At rest: the keys used most, large.
        GridLayout {
            id: topGrid
            visible: root.mode === "top"
            Layout.fillWidth: true
            columns: 3
            columnSpacing: 10
            rowSpacing: 10
            Repeater {
                model: Actions.topKeys
                Rectangle {
                    id: tile
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    implicitHeight: root.tileHeight
                    radius: Theme.radiusSmall
                    color: tileMouse.containsMouse ? Qt.tint(Theme.surface, Theme.glassHover) : Theme.surface
                    border.color: Theme.border
                    border.width: Theme.borderWidth
                    Accessible.role: Accessible.Button
                    Accessible.name: tile.modelData.title + ", " + KeysLogic.said(tile.modelData.key)
                    Column {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 14
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10
                        KeyChord { keys: tile.modelData.key; large: true }
                        Label {
                            width: parent.width
                            text: tile.modelData.title
                            font.pixelSize: Math.round(16 * Appearance.textScale)
                            strong: true
                        }
                    }
                    MouseArea {
                        id: tileMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.select(tile.modelData)
                    }
                }
            }
        }
        // A key asked about: the chord large, what it does under it; as
        // tall as the keys it replaces, so nothing below moves.
        Rectangle {
            id: answer
            visible: root.mode !== "top"
            Layout.fillWidth: true
            implicitHeight: root.bandHeight
            radius: Theme.radiusSmall
            color: Theme.surface
            border.color: root.mode === "answer" ? Theme.accent : Theme.border
            border.width: root.mode === "answer" ? 2 : Theme.borderWidth
            readonly property var chord: root.mode === "free" ? root.freeChord : root.selAction ? root.selAction.key : []
            Column {
                anchors.left: parent.left
                anchors.leftMargin: 24
                anchors.right: runButton.left
                anchors.rightMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: 16
                KeyChord {
                    id: answerChord
                    visible: root.mode !== "none"
                    keys: answer.chord
                    large: true
                }
                Label {
                    id: answerText
                    width: parent.width
                    text: root.mode === "free" ? KeysLogic.freeWord(root.freeChord)
                        : root.mode === "none" ? "No key has “" + root.q + "”"
                        : root.notOne ? root.selAction.title + ": press it yourself"
                        : root.selAction ? root.selAction.title : ""
                    font.pixelSize: Math.round(26 * Appearance.textScale)
                    strong: root.mode === "answer"
                    color: root.mode === "answer" ? Theme.text : Theme.subtext
                }
            }
            Button {
                id: runButton
                anchors.right: parent.right
                anchors.rightMargin: 20
                anchors.verticalCenter: parent.verticalCenter
                visible: root.mode === "answer" && KeysLogic.plan(root.selAction) !== null
                width: visible ? implicitWidth : 0
                text: "Run"
                icon: "play"
                primary: true
                label: "Run " + (root.selAction ? root.selAction.title : "")
                onClicked: root.run(root.selAction)
            }
        }

        // ---- Find, by a word or by a key
        Field {
            id: filter
            Layout.fillWidth: true
            placeholder: root.waiting ? "Press a key: it is looked up with Super" : "Type a word, or hold Ctrl or Alt and press a key"
            forwardKeys: [catcher]
        }

        // ---- The groups, as chips: 1 to 5, 0 for All; Tab waits for a key.
        Item {
            Layout.fillWidth: true
            implicitHeight: 40
            Row {
                id: chipRow
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8
                Repeater {
                    model: KeysLogic.chips(Actions.keysPanel.keyGroups)
                    Rectangle {
                        id: chip
                        required property var modelData
                        readonly property bool on: root.q === "" ? root.group === modelData.id : modelData.id === ""
                        width: chipContent.implicitWidth + 24
                        height: 38
                        radius: Theme.radiusSmall
                        color: on ? Theme.accent : chipMouse.containsMouse ? Theme.surface : Theme.raised
                        Accessible.role: Accessible.Button
                        Accessible.name: chip.modelData.title + ", key " + chip.modelData.digit + (chip.on ? ", shown" : "")
                        Row {
                            id: chipContent
                            anchors.centerIn: parent
                            spacing: 8
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: chip.modelData.digit
                                font.family: Theme.font
                                font.features: { "tnum": 1 }
                                small: true
                                color: chip.on ? Theme.accentInk : Theme.muted
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: chip.modelData.title
                                font.pixelSize: Math.round(15 * Appearance.textScale)
                                strong: chip.on
                                color: chip.on ? Theme.accentInk : Theme.text
                            }
                        }
                        MouseArea {
                            id: chipMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.pickGroup(chip.modelData.id)
                        }
                    }
                }
            }
            Rectangle {
                id: pressChip
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: pressContent.implicitWidth + 24
                height: 38
                radius: Theme.radiusSmall
                color: root.waiting ? Theme.accent : pressMouse.containsMouse ? Theme.surface : Theme.raised
                Accessible.role: Accessible.Button
                Accessible.name: "Press a key, Tab"
                Row {
                    id: pressContent
                    anchors.centerIn: parent
                    spacing: 8
                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: "keyboard"
                        size: 22
                        weight: 2
                        color: root.waiting ? Theme.accentInk : Theme.text
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.waiting ? "Waiting for a key" : "Press a key"
                        font.pixelSize: Math.round(15 * Appearance.textScale)
                        strong: root.waiting
                        color: root.waiting ? Theme.accentInk : Theme.text
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: !root.waiting
                        text: "Tab"
                        font.family: Theme.font
                        font.features: { "tnum": 1 }
                        small: true
                        color: Theme.muted
                    }
                }
                MouseArea {
                    id: pressMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { root.waiting = !root.waiting; filter.input.forceActiveFocus(); }
                }
            }
        }

        // ---- The keys: two columns, read down the left, then the right.
        Flickable {
            id: flick
            Layout.fillWidth: true
            // The selection is kept in view.
            // As tall as the tallest group, so a chip never moves what is
            // around it; All scrolls in it. Never taller than the screen
            // leaves room for.
            implicitHeight: Math.min(KeysLogic.tallest(Actions.keysPanel.actions, Actions.keysPanel.keyGroups) * 36 + 30, Math.max(240, root.Window.height - 470))
            contentHeight: cols.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            function keepInView(item) {
                if (!item) return;
                const p = item.mapToItem(cols, 0, 0);
                if (p.y < contentY) contentY = p.y;
                else if (p.y + item.height > contentY + height) contentY = p.y + item.height - height;
            }
            // Where the list is, when it is longer than its place.
            Rectangle {
                parent: flick
                visible: flick.contentHeight > flick.height + 1
                anchors.right: parent.right
                width: 3
                y: flick.height * flick.contentY / flick.contentHeight
                height: flick.height * flick.height / flick.contentHeight
                color: Theme.border
            }
            Row {
                id: cols
                width: Math.floor(flick.width - 8)
                spacing: 28
                Repeater {
                    model: [root.lay.left, root.lay.right]
                    Column {
                        id: column
                        required property var modelData
                        width: Math.floor((cols.width - cols.spacing) / 2)
                        spacing: 2
                        Repeater {
                            model: column.modelData
                            Loader {
                                id: entry
                                required property var modelData
                                width: column.width
                                // ADR 0315: its place is known before it is
                                // built; built once it comes near the view,
                                // kept after, so an open builds the rows in
                                // view, not every key.
                                height: entry.modelData.h
                                readonly property bool near: KeysLogic.near(entry.modelData, flick.contentY, flick.height)
                                property bool seen: false
                                onNearChanged: if (near) seen = true
                                active: entry.seen || entry.near
                                readonly property bool on: entry.modelData.action !== undefined && root.selAction !== null && root.selAction.id === entry.modelData.action.id && (root.answered || root.q !== "")
                                // The entry, built or not, is brought into
                                // view; it is built there.
                                onOnChanged: if (on) Qt.callLater(() => flick.keepInView(entry))
                                sourceComponent: entry.modelData.action ? rowComp : titleComp
                                Component {
                                    id: titleComp
                                    SectionTitle { width: entry.width; text: entry.modelData.title }
                                }
                                Component {
                                    id: rowComp
                                    Rectangle {
                                        id: keyRow
                                        readonly property var a: entry.modelData.action
                                        readonly property bool on: entry.on
                                        width: entry.width
                                        height: entry.height
                                        radius: Theme.radiusSmall
                                        color: on ? Theme.accentSoft : rowMouse.containsMouse ? Theme.glassHover : "transparent"
                                        border.color: on ? Theme.accent : "transparent"
                                        border.width: on ? 2 : 0
                                        Accessible.role: Accessible.ListItem
                                        Accessible.name: a.title + ", " + KeysLogic.said(a.key)
                                        Label {
                                            anchors.left: parent.left
                                            anchors.leftMargin: 10
                                            anchors.right: rowChord.left
                                            anchors.rightMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: keyRow.a.title
                                            font.pixelSize: Math.round(14 * Appearance.textScale)
                                            strong: keyRow.on
                                            color: Theme.text
                                        }
                                        KeyChord {
                                            id: rowChord
                                            anchors.right: parent.right
                                            anchors.rightMargin: 6
                                            anchors.verticalCenter: parent.verticalCenter
                                            keys: keyRow.a.key
                                        }
                                        MouseArea {
                                            id: rowMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: root.select(keyRow.a)
                                            onDoubleClicked: root.run(keyRow.a)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: KeysLogic.hints(root.waiting, root.q !== "" || root.answered, Actions.keysPanel.keyGroups.length)
        }
    }
}
