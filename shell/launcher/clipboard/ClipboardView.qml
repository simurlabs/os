import QtQuick
import qs.services
import qs.components
import "../../services/ClipboardLogic.js" as Logic

// Clipboard, the menu's Clipboard tab (ADR 0329): SUPER+V, or the tab.
// At the top a search field that has the keys, how many copies are kept
// on this computer and Pause. Under it the pins, each pasted with Alt and
// its number. Then what was copied, newest first, in sections (Just now,
// Today, Yesterday, Earlier): each row says what it is with a tile (a
// picture's own thumbnail, a colour's swatch, a glyph for a link, an
// address, code, files, a key) and how long ago, or for a key how long
// before it forgets itself. Beside the list the one chosen, large: a
// picture as it is, a link's place and path, a colour three ways, words
// as they are, a key kept out of sight; under it where it came from and
// what can be done with it.
//
// Keys (ADR 0255): typing searches (words, the app it came from, or a
// kind: "image", "link", "colour", "key"); Up and Down choose; Enter
// pastes into the window in front, Shift+Enter only copies, Alt+Enter
// opens a link, a picture, a file or an address; Ctrl+P pins or unpins;
// Delete forgets one, Shift+Delete twice forgets all but the pins;
// Alt+1 to Alt+9 pastes a pin; Ctrl+H shows a key; Esc clears the words,
// then goes back. Nothing is read or run here: services/Clipboard.qml.
FocusScope {
    id: root
    signal back
    // The room the card gives the page.
    property real avail: 540
    implicitHeight: root.avail

    readonly property string words: field.text.trim()
    readonly property var rows: Clipboard.rows(root.words)
    // The entry chosen, by its id, and its row in `rows` (never a section's
    // head): a copy arriving above it, or a key forgotten, moves the row,
    // never the choice (CodeRabbit and Graphite on #388).
    property var chosen: null
    property int at: -1
    readonly property var cur: root.at >= 0 && root.at < root.rows.length && root.rows[root.at].entry ? root.rows[root.at].entry : null
    property bool reveal: false
    // Shift+Delete once arms forgetting all; again does it.
    property bool clearing: false
    onCurChanged: {
        root.reveal = false;
        root.clearing = false;
    }
    onRowsChanged: root.place()
    Component.onCompleted: root.place()
    // The chosen entry's row again; when it is gone, the one now nearest
    // where it was. The list keeps it in view.
    function place() {
        let i = root.chosen === null ? -1 : root.rows.findIndex(r => r.entry && r.entry.id === root.chosen);
        if (i < 0)
            i = root.firstEntry(Math.min(Math.max(root.at, 0), root.rows.length - 1), 1);
        root.choose(i);
        Qt.callLater(() => {
            if (root.at >= 0)
                list.positionViewAtIndex(root.at, ListView.Contain);
        });
    }
    function choose(i) {
        root.at = i;
        root.chosen = i >= 0 && i < root.rows.length && root.rows[i].entry ? root.rows[i].entry.id : null;
    }

    function focusField() {
        field.input.forceActiveFocus();
    }
    function firstEntry(from, step) {
        for (let i = from; i >= 0 && i < root.rows.length; i += step)
            if (root.rows[i].entry)
                return i;
        for (let i = from; i >= 0 && i < root.rows.length; i -= step)
            if (root.rows[i].entry)
                return i;
        return -1;
    }
    function move(step) {
        let i = root.at;
        for (let n = 0; n < Math.abs(step); n++) {
            let j = i + Math.sign(step);
            while (j >= 0 && j < root.rows.length && !root.rows[j].entry)
                j += Math.sign(step);
            if (j < 0 || j >= root.rows.length)
                break;
            i = j;
        }
        root.choose(i);
        list.positionViewAtIndex(Math.max(0, i), ListView.Contain);
    }
    // A pin's number pressed with Alt.
    function pastePin(n) {
        const p = Clipboard.pins[n - 1];
        if (p)
            Clipboard.paste(p);
    }
    function forget() {
        if (!root.cur)
            return;
        Clipboard.remove(root.cur.id);
    }
    function forgetAll() {
        if (!root.clearing) {
            root.clearing = true;
            return;
        }
        root.clearing = false;
        Clipboard.clear();
    }

    function keys(event) {
        const shift = event.modifiers & Qt.ShiftModifier;
        const ctrl = event.modifiers & Qt.ControlModifier;
        const alt = event.modifiers & Qt.AltModifier;
        Ui.keysShown = true;
        // Forgetting never repeats while the key is held: one press, one
        // entry; all of them takes two presses (CodeRabbit on #388).
        if (event.key === Qt.Key_Delete && event.isAutoRepeat) {
            event.accepted = true;
            return;
        }
        if (alt && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
            root.pastePin(event.key - Qt.Key_0);
        } else if (event.key === Qt.Key_Up) {
            root.move(-1);
        } else if (event.key === Qt.Key_Down) {
            root.move(1);
        } else if (event.key === Qt.Key_PageUp) {
            root.move(-8);
        } else if (event.key === Qt.Key_PageDown) {
            root.move(8);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (alt)
                Clipboard.open(root.cur);
            else if (shift)
                Clipboard.copy(root.cur);
            else
                Clipboard.paste(root.cur);
        } else if (ctrl && event.key === Qt.Key_P) {
            if (root.cur)
                Clipboard.togglePin(root.cur.id);
        } else if (ctrl && event.key === Qt.Key_H) {
            root.reveal = !root.reveal;
        } else if (event.key === Qt.Key_Delete && shift) {
            root.forgetAll();
        } else if (event.key === Qt.Key_Delete) {
            root.forget();
        } else if (event.key === Qt.Key_Escape) {
            // The question it asks goes first; else Esc closes (ADR 0342).
            if (root.clearing)
                root.clearing = false;
            else
                Ui.launcherOpen = false;
        } else if (event.key === Qt.Key_Backspace && field.text === "") {
            root.back();
        } else
            return;
        event.accepted = true;
    }

    // A key that reaches the page itself (a button had the keys) does the
    // same, and one that types goes back to the search (Greptile on #388).
    Keys.onPressed: event => {
        Ui.key(event);
        root.keys(event);
        if (!event.accepted && event.text !== "" && event.text.charCodeAt(0) >= 32 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            root.focusField();
            field.input.insert(field.input.cursorPosition, event.text);
            event.accepted = true;
        }
    }
    // A button pressed gives the keys back to the search.
    function done() {
        root.focusField();
    }

    // ---- The search, and how much is kept.
    Field {
        id: field
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        implicitHeight: 46
        radius: Math.min(height / 2, Theme.radiusPill)
        placeholder: "Search what you copied"
        endInset: keptRow.width + 12
        input.Keys.priority: Keys.BeforeItem
        input.Keys.onPressed: event => {
            Ui.key(event);
            root.keys(event);
        }
        Row {
            id: keptRow
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: Clipboard.kept
                small: true
                color: Clipboard.paused ? Theme.warning : Theme.muted
            }
            Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: 1
                height: 14
                color: Theme.border
            }
            Item {
                id: pause
                anchors.verticalCenter: parent.verticalCenter
                width: pauseRow.implicitWidth
                height: 28
                // A control of its own: Tab reaches it, Enter or Space turns
                // it, the ring shows it has the keys (CodeRabbit on #388).
                activeFocusOnTab: true
                readonly property int radius: Theme.radiusSmall
                Accessible.role: Accessible.Button
                Accessible.name: Clipboard.paused ? "Resume keeping copies" : "Pause keeping copies"
                Accessible.focusable: true
                Accessible.onPressAction: Clipboard.setPaused(!Clipboard.paused)
                Keys.onPressed: event => {
                    Ui.key(event);
                    if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
                        Clipboard.setPaused(!Clipboard.paused);
                        event.accepted = true;
                    }
                }
                FocusRing {}
                Row {
                    id: pauseRow
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 6
                    Icon {
                        anchors.verticalCenter: parent.verticalCenter
                        name: Clipboard.paused ? "play" : "pause"
                        size: 14
                        color: (pauseMouse.containsMouse && !Ui.keysShown) ? Theme.text : Theme.subtext
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: Clipboard.paused ? "Resume" : "Pause"
                        small: true
                        color: (pauseMouse.containsMouse && !Ui.keysShown) ? Theme.text : Theme.subtext
                    }
                }
                MouseArea {
                    id: pauseMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        Clipboard.setPaused(!Clipboard.paused);
                        root.done();
                    }
                }
            }
        }
    }

    // ---- The pins: Alt+1 to Alt+9.
    Flow {
        id: pins
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: field.bottom
        anchors.topMargin: visible ? 16 : 0
        visible: Clipboard.pins.length > 0
        height: visible ? implicitHeight : 0
        spacing: 8
        Label {
            text: "Pinned"
            small: true
            color: Theme.muted
            height: 32
        }
        Repeater {
            model: Clipboard.pins
            Rectangle {
                id: chip
                required property var modelData
                required property int index
                height: 32
                width: Math.min(chipRow.implicitWidth + 20, 260)
                radius: Math.min(height / 2, Theme.radiusPill)
                color: (chipMouse.containsMouse && !Ui.keysShown) ? Qt.alpha(Theme.text, 0.11) : Theme.glassHover
                border.width: 1
                border.color: Qt.alpha(Theme.text, 0.10)
                Accessible.role: Accessible.Button
                Accessible.name: "Paste pin " + (chip.index + 1) + ": " + Logic.label(chip.modelData)
                Accessible.onPressAction: Clipboard.paste(chip.modelData)
                Row {
                    id: chipRow
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 7
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: String(chip.index + 1)
                        small: true
                        color: Theme.accent
                        font.weight: Font.DemiBold
                    }
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: chip.modelData.kind === "color"
                        width: 12
                        height: 12
                        radius: width / 2
                        color: visible && Logic.color(chip.modelData.text) ? Logic.color(chip.modelData.text).css : "transparent"
                    }
                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, 200)
                        text: Logic.label(chip.modelData)
                        small: true
                    }
                }
                MouseArea {
                    id: chipMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Clipboard.paste(chip.modelData)
                }
            }
        }
    }

    // ---- What was copied.
    ListView {
        id: list
        anchors.left: parent.left
        anchors.top: pins.bottom
        anchors.topMargin: 12
        anchors.bottom: hints.top
        anchors.bottomMargin: 8
        width: Math.round(root.width * 0.53)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: root.rows
        spacing: 2
        delegate: Item {
            id: row
            required property var modelData
            required property int index
            readonly property var e: modelData.entry || null
            readonly property bool on: row.index === root.at
            readonly property bool lit: row.on && Ui.keysShown
            width: list.width
            height: row.e ? 42 : (row.index === 0 ? 22 : 30)
            Label {
                visible: !row.e
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 6
                x: 12
                text: row.modelData.head || ""
                small: true
                font.weight: Font.DemiBold
                color: Theme.muted
            }
            Rectangle {
                visible: !!row.e
                anchors.fill: parent
                radius: Theme.radiusSmall
                color: row.lit ? Theme.cursorFill : ((rowMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent")
                border.width: row.lit || (rowMouse.containsMouse && !Ui.keysShown) ? 1 : 0
                border.color: row.lit ? Theme.cursorEdge : Theme.glassEdge
            }
            KindTile {
                id: tile
                visible: !!row.e
                x: 8
                anchors.verticalCenter: parent.verticalCenter
                entry: row.e
            }
            Label {
                visible: !!row.e
                anchors.left: tile.right
                anchors.leftMargin: 12
                anchors.right: meta.left
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: !row.e ? "" : row.e.kind === "secret" ? "\u2022\u2022\u2022\u2022 \u2022\u2022\u2022\u2022 \u2022\u2022\u2022\u2022 \u2022\u2022\u2022\u2022   Key" : Logic.detail(row.e) !== "" ? Logic.label(row.e) + "  \u00b7  " + Logic.detail(row.e) : Logic.label(row.e)
                color: row.on ? Theme.text : Qt.alpha(Theme.text, 0.86)
            }
            Label {
                id: meta
                visible: !!row.e
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: !row.e ? "" : row.e.kind === "secret" ? "forgets in " + Logic.forgetIn(row.e, Clipboard.now) : (row.e.pinned ? "Pinned  \u00b7  " : "") + Logic.age(row.e.at, Clipboard.now)
                small: true
                color: row.e && row.e.kind === "secret" ? Theme.warning : Theme.muted
                font.features: ({
                        "tnum": 1
                    })
            }
            MouseArea {
                id: rowMouse
                anchors.fill: parent
                enabled: !!row.e
                hoverEnabled: true
                onClicked: {
                    root.choose(row.index);
                    root.done();
                }
                onDoubleClicked: Clipboard.paste(row.e)
            }
        }
    }

    // Nothing yet, or nothing found.
    Column {
        anchors.centerIn: list
        visible: root.rows.length === 0
        spacing: 8
        Icon {
            anchors.horizontalCenter: parent.horizontalCenter
            name: "clipboard"
            size: 28
            color: Theme.muted
        }
        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.words !== "" ? "Nothing you copied has \u201c" + root.words + "\u201d" : Clipboard.paused ? "Paused: copies are not kept" : "What you copy shows here"
            color: Theme.subtext
        }
    }

    // ---- The one chosen, large.
    Rectangle {
        id: pane
        anchors.left: list.right
        anchors.leftMargin: 18
        anchors.right: parent.right
        anchors.top: list.top
        anchors.bottom: hints.top
        anchors.bottomMargin: 12
        radius: Theme.radiusInner
        color: Qt.alpha(Theme.text, 0.035)
        border.width: 1
        border.color: Qt.alpha(Theme.text, 0.07)
        clip: true
        visible: root.cur !== null

        Item {
            id: show
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: facts.top
            anchors.margins: 16
            anchors.bottomMargin: 12
            readonly property string kind: root.cur ? root.cur.kind : ""

            // The whole picture, in the middle of the pane with room around
            // it, never larger than it is; sharp at the screen's pixels and
            // framed where it is drawn.
            Image {
                id: picture
                visible: show.kind === "image"
                anchors.centerIn: parent
                readonly property real w: show.kind === "image" && root.cur.width ? root.cur.width : parent.width
                readonly property real h: show.kind === "image" && root.cur.height ? root.cur.height : parent.height
                readonly property real fit: Math.min(1, parent.width * 0.84 / Math.max(1, w), parent.height * 0.84 / Math.max(1, h))
                width: Math.round(w * fit)
                height: Math.round(h * fit)
                source: show.kind === "image" ? "file://" + root.cur.path : ""
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                smooth: true
                mipmap: true
                sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)
                sourceSize.height: Math.ceil(height * Screen.devicePixelRatio)
                Rectangle {
                    anchors.centerIn: parent
                    width: picture.paintedWidth
                    height: picture.paintedHeight
                    color: "transparent"
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.10)
                }
            }
            Column {
                visible: show.kind === "link"
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 8
                Rectangle {
                    width: 44
                    height: 44
                    radius: Theme.radiusInner
                    color: Theme.glassHover
                    Icon {
                        anchors.centerIn: parent
                        name: "globe"
                        size: 22
                        color: Theme.accent
                    }
                }
                Item {
                    width: 1
                    height: 4
                }
                Label {
                    width: parent.width
                    text: show.kind === "link" ? Logic.linkParts(root.cur.text).host : ""
                    font.pixelSize: 24
                    font.weight: Font.DemiBold
                }
                Label {
                    width: parent.width
                    text: show.kind === "link" ? Logic.linkParts(root.cur.text).rest : ""
                    color: Theme.subtext
                    font.pixelSize: 13
                    wrapMode: Text.WrapAnywhere
                    maximumLineCount: 4
                }
            }
            Column {
                id: swatch
                visible: show.kind === "color" && c !== null
                anchors.fill: parent
                spacing: 12
                readonly property var c: show.kind === "color" ? Logic.color(root.cur.text) : null
                Rectangle {
                    width: parent.width
                    height: Math.max(40, parent.height - 92)
                    radius: Theme.radiusSmall
                    color: swatch.c ? swatch.c.css : "transparent"
                    border.width: 1
                    border.color: Qt.alpha(Theme.text, 0.10)
                }
                Repeater {
                    model: swatch.c ? [["HEX", swatch.c.hex], ["RGB", swatch.c.rgb], ["HSL", swatch.c.hsl]] : []
                    Row {
                        required property var modelData
                        spacing: 10
                        Label {
                            width: 40
                            text: modelData[0]
                            small: true
                            color: Theme.muted
                        }
                        Label {
                            text: modelData[1]
                            small: true
                            font.features: ({
                                    "tnum": 1
                                })
                        }
                    }
                }
            }
            Column {
                visible: show.kind === "secret" && !root.reveal
                anchors.centerIn: parent
                spacing: 10
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 56
                    height: 56
                    radius: width / 2
                    color: Qt.alpha(Theme.warning, 0.14)
                    Icon {
                        anchors.centerIn: parent
                        name: "lock"
                        size: 26
                        color: Theme.warning
                    }
                }
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "Kept out of sight"
                    font.pixelSize: 18
                    font.weight: Font.DemiBold
                }
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "It looks like a key, so it stays in memory only"
                    small: true
                    color: Theme.subtext
                }
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.cur && show.kind === "secret" ? "and forgets itself in " + Logic.forgetIn(root.cur, Clipboard.now) + "." : ""
                    small: true
                    color: Theme.subtext
                }
            }
            // Words as they are: text, code, an address, a number, files,
            // and a key once shown.
            Flickable {
                id: words
                // A colour that does not read shows its words (Greptile on #388).
                visible: show.kind !== "" && show.kind !== "image" && show.kind !== "link" && !(show.kind === "color" && swatch.c !== null) && (show.kind !== "secret" || root.reveal)
                anchors.fill: parent
                contentHeight: wordsText.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                Text {
                    id: wordsText
                    width: words.width
                    text: !root.cur || root.cur.type !== "text" ? "" : show.kind === "file" ? Logic.fileNames(root.cur.text).join("\n") : root.cur.text.slice(0, 20000)
                    color: Theme.text
                    textFormat: Text.PlainText
                    wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                    font.family: Theme.font
                    font.pixelSize: show.kind === "email" || show.kind === "phone" ? 22 : 14
                    lineHeight: 1.25
                }
            }
        }
        Label {
            id: facts
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: acts.top
            anchors.margins: 16
            anchors.bottomMargin: 12
            small: true
            color: Theme.muted
            text: {
                const e = root.cur;
                if (!e)
                    return "";
                const parts = [];
                if (e.type === "image")
                    parts.push(Logic.pictureKind(e.mime) + ", " + Logic.size(e.bytes || 0));
                if (e.from)
                    parts.push("From " + e.from);
                parts.push(Logic.age(e.at, Clipboard.now) === "now" ? "just now" : Logic.age(e.at, Clipboard.now));
                if (e.kind === "secret")
                    parts.push("not in the history file");
                else if (e.type === "text")
                    parts.push(e.text.length + (e.text.length === 1 ? " character" : " characters"));
                return parts.join("  \u00b7  ");
            }
        }
        // Forget, at the end of the row, as a glyph.
        IconButton {
            id: forgetButton
            anchors.right: parent.right
            anchors.rightMargin: 12
            anchors.bottom: parent.bottom
            // Level with the first row of buttons (36 high).
            anchors.bottomMargin: 16 + (36 - height) / 2
            name: "x"
            label: "Forget this"
            onClicked: {
                root.forget();
                root.done();
            }
        }
        Flow {
            id: acts
            anchors.left: parent.left
            anchors.right: forgetButton.left
            anchors.bottom: parent.bottom
            anchors.margins: 16
            spacing: 8
            Button {
                text: "Paste"
                primary: true
                onClicked: Clipboard.paste(root.cur)
            }
            Button {
                text: "Copy"
                onClicked: {
                    Clipboard.copy(root.cur);
                    root.done();
                }
            }
            Button {
                visible: Clipboard.canOpen(root.cur)
                text: "Open"
                onClicked: Clipboard.open(root.cur)
            }
            Button {
                visible: root.cur !== null && root.cur.kind === "secret"
                text: root.reveal ? "Hide" : "Show"
                onClicked: {
                    root.reveal = !root.reveal;
                    root.done();
                }
            }
            Button {
                visible: root.cur !== null && root.cur.kind !== "secret"
                text: root.cur && root.cur.pinned ? "Unpin" : "Pin"
                onClicked: {
                    Clipboard.togglePin(root.cur.id);
                    root.done();
                }
            }
        }
    }

    // Forget all asks first, in words: the only line at the foot, and
    // only while it asks (no key hints, Saman).
    Label {
        id: hints
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: root.clearing ? implicitHeight : 0
        visible: root.clearing
        text: "Shift+Delete again forgets all but the pins \u00B7 Esc keeps them"
        small: true
        color: Theme.warning
        elide: Text.ElideRight
    }
}
