import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Fonts, a page of the menu's System tab (ADR 0339): one search and one
// list of the fonts that can write the whole interface, each name drawn
// in its own face, a font installed since the last look marked New. The
// tick is the system's font; Enter, Space or a click sets it. The code
// font is not chosen here; Persian falls back to Vazirmatn.
// Up and Down choose (round at the ends), a letter searches, Backspace
// with no words goes back to System, Esc closes the menu (ADR 0342).
FocusScope {
    id: root
    signal back
    implicitHeight: col.implicitHeight

    readonly property string words: field.text.trim().toLowerCase()
    readonly property var shown: Fonts.fonts.filter(f => root.words === "" || f.family.toLowerCase().indexOf(root.words) >= 0)
    property int at: 0
    readonly property var cur: root.shown[root.at] || null

    Component.onCompleted: Fonts.load()
    function focusField() {
        field.input.forceActiveFocus();
    }
    // A new list (the fonts read, a search): the font in use is chosen,
    // else the first.
    onShownChanged: {
        const i = root.shown.findIndex(f => f.family === Fonts.sans);
        root.at = Math.max(0, i);
        Qt.callLater(root.reveal);
    }
    // The row the keys are on, in sight on a short screen.
    onAtChanged: Qt.callLater(root.reveal)
    function reveal() {
        const row = rows.itemAt(root.at);
        let view = root.parent;
        while (view && view.contentY === undefined)
            view = view.parent;
        if (!row || !view)
            return;
        const p = row.mapToItem(view.contentItem, 0, 0);
        if (p.y < view.contentY)
            view.contentY = root.at === 0 ? 0 : Math.max(0, p.y - 8);
        else if (p.y + row.height > view.contentY + view.height)
            view.contentY = p.y + row.height - view.height + 8;
    }
    function choose(i) {
        const f = root.shown[i];
        if (!f)
            return;
        root.at = i;
        Fonts.set(f.family);
    }

    // Every key of the page, from the list and from the search.
    function keys(event) {
        Ui.keysShown = true;
        const k = event.key;
        const n = root.shown.length;
        if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Down && n > 0)
            root.at = (root.at + 1) % n;
        else if (k === Qt.Key_Up && n > 0)
            root.at = (root.at - 1 + n) % n;
        else if (k === Qt.Key_Return || k === Qt.Key_Enter)
            root.choose(root.at);
        else if (k === Qt.Key_Space && field.text === "")
            // No words to type a space into: Space sets.
            root.choose(root.at);
        else if (k === Qt.Key_Backspace && field.text === "")
            root.back();
        else
            return;
        event.accepted = true;
    }
    Keys.onPressed: event => {
        Ui.key(event);
        root.keys(event);
        // A key that types goes to the search.
        if (!event.accepted && event.text !== "" && event.text.charCodeAt(0) > 32 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier))) {
            root.focusField();
            field.input.insert(field.input.cursorPosition, event.text);
            event.accepted = true;
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 14
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton {
                name: Ui.rightToLeft ? "chevron-right" : "chevron-left"
                size: 18
                label: "Back to System"
                onClicked: root.back()
            }
            Label {
                text: "Fonts"
                font.pixelSize: 16
                strong: true
            }
        }
        Field {
            id: field
            Layout.fillWidth: true
            placeholder: "Search fonts"
            forwardKeys: [fieldKeys]
        }
        // The search's keys, before it edits: the arrows, Enter and Esc.
        Item {
            id: fieldKeys
            Keys.onPressed: event => {
                Ui.key(event);
                root.keys(event);
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: rowsCol.implicitHeight
            visible: root.shown.length > 0
            radius: Theme.radiusInner
            color: Qt.alpha(Theme.raised, 0.45)
            Column {
                id: rowsCol
                width: parent.width
                Repeater {
                    id: rows
                    model: root.shown
                    Rectangle {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool chosen: root.at === row.index
                        readonly property bool used: row.modelData.family === Fonts.sans
                        objectName: "fontRow"
                        width: rowsCol.width
                        height: 50
                        radius: Theme.radiusInner
                        color: row.chosen && Ui.keysShown ? Theme.cursorFill : (rowMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: row.modelData.family
                        Accessible.checked: row.used
                        Accessible.onPressAction: root.choose(row.index)
                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16
                            anchors.right: marks.left
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            text: row.modelData.family
                            font.family: row.modelData.family
                            font.pixelSize: Math.round(17 * Appearance.textScale)
                            color: row.chosen || row.used ? Theme.text : Theme.subtext
                            elide: Text.ElideRight
                        }
                        Row {
                            id: marks
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 10
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: row.modelData.fresh === true
                                text: "New"
                                small: true
                                color: Theme.muted
                            }
                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: row.used
                                name: "check"
                                size: 16
                                color: Theme.accent
                            }
                        }
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.choose(row.index);
                                root.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: Fonts.error !== "" || (root.words !== "" && root.shown.length === 0)
            text: Fonts.error !== "" ? Fonts.error : "No font matches"
            small: true
            color: Fonts.error !== "" ? Theme.danger : Theme.muted
            wrapMode: Text.WordWrap
        }
    }
}
