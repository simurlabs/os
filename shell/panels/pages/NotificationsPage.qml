import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../../services/Notify.js" as Notify

// The notification centre (ADR 0194, 0207), calm and whole (ADR 0200).
// The answer first: how many are new, large, and from how many apps, or
// why cards are waiting here. Then two plain rows: do not disturb and the
// daily quiet hours (Enter or Left/Right turn them; the hours show under
// it while it is on). Then the notifications, grouped by app, newest first,
// as quiet rows with no boxes: a 6 px square before an unread title, the
// body under it, its actions as words. Up and Down move, Enter does the
// notification's own action, 1 to 3 its other actions, Delete closes it,
// Shift+Delete closes the app's, C twice clears all. The keyboard stays on
// the panel when a row goes. SUPER+CTRL+I, the bar's bell, or the menu.
// What it shows is read when the centre closes.
FocusScope {
    id: root
    property Item first: dndRow
    readonly property int preferredWidth: 440
    implicitHeight: col.implicitHeight
    readonly property var groups: Notify.groups(Notifications.rows)
    // Apps opened past their first three.
    property var expanded: ({})
    property double now: Date.now()
    Timer {
        interval: 30000
        repeat: true
        running: true
        onTriggered: root.now = Date.now()
    }

    // Cards on the screen are in here too: they leave the corner.
    Component.onCompleted: {
        Notifications.cards = [];
        // The newest notification is chosen first, once the rows are made.
        Qt.callLater(() => Qt.callLater(() => {
                const n = root.notes();
                if (n.length > 0)
                    n[0].forceActiveFocus();
            }));
    }
    Component.onDestruction: Notifications.markAllRead()

    readonly property int newCount: Notifications.rows.filter(r => !r.read).length
    readonly property int appCount: groups.length

    // ADR 0200: C twice within 3 s clears all; Esc lets it go.
    property bool clearArmed: false
    Timer {
        id: clearTimer
        interval: 3000
        onTriggered: root.clearArmed = false
    }
    function clearAll() {
        if (Notifications.rows.length === 0)
            return;
        if (!root.clearArmed) {
            root.clearArmed = true;
            clearTimer.restart();
            return;
        }
        root.clearArmed = false;
        const n = Notifications.rows.length;
        Notifications.clearAll();
        summary.say("Cleared " + n);
        root.refind();
    }

    // The keyboard follows the row that was chosen when one goes, and never
    // falls off the panel (ADR 0200).
    property string chosenKey: ""
    property int chosenAt: 0
    function notes() {
        const out = [];
        for (let i = 0; i < groupRep.count; i++) {
            const g = groupRep.itemAt(i);
            if (!g)
                continue;
            for (let j = 0; j < g.noteCount; j++) {
                const n = g.noteAt(j);
                if (n)
                    out.push(n);
            }
        }
        return out;
    }
    function firstNote() {
        const n = notes();
        return n.length > 0 ? n[0] : dndRow;
    }
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                root.refind();
        }
    }
    function refind() {
        Qt.callLater(() => {
            if (root.focusInside())
                return;
            const n = root.notes();
            const it = n.length > 0 ? n[Math.min(root.chosenAt, n.length - 1)] : dndRow;
            it.forceActiveFocus();
        });
    }
    function close(row, key) {
        root.chosenAt = Math.max(0, root.notes().indexOf(row));
        Notifications.dismiss(key);
        summary.say("Closed");
        root.refind();
    }
    function closeApp(row, app) {
        root.chosenAt = Math.max(0, root.notes().indexOf(row));
        Notifications.dismissApp(app);
        summary.say("Closed " + app);
        root.refind();
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_C && !(event.modifiers & Qt.ControlModifier)) {
            root.clearAll();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.clearArmed) {
            root.clearArmed = false;
            event.accepted = true;
        }
    }

    // The keys the chosen row takes, named for what they do.
    readonly property var hints: {
        const f = root.Window.activeFocusItem;
        const h = [];
        if (root.clearArmed)
            return [["C", "Clear all"], ["Esc", "Keep"]];
        if (f && f.isNote) {
            if (f.modelData.hasDefault)
                h.push(["Enter", "Open"]);
            const acts = f.offers;
            if (acts.length > 0)
                h.push(["1", acts[0].text]);
            h.push(["Del", "Close"]);
        } else if (f && f.toggles)
            h.push(["Enter", "Turn " + (f.on ? "off" : "on")]);
        else if (f && f.isMore)
            h.push(["Enter", f.title]);
        if (Notifications.rows.length > 0 && h.length < 3)
            h.push(["C C", "Clear all"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            title: "Notifications"
            onBack: Ui.back()
        }

        // The answer first: how many are new, and from where.
        Item {
            id: summary
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            implicitHeight: sumBig.implicitHeight + sumLine.implicitHeight + 2
            property string said: ""
            function say(t) {
                said = t;
                sayTimer.restart();
            }
            Timer {
                id: sayTimer
                interval: 1800
                onTriggered: summary.said = ""
            }
            Label {
                id: sumBig
                anchors.left: parent.left
                anchors.right: parent.right
                text: root.clearArmed ? "Press C again to clear all" : summary.said !== "" ? "✓ " + summary.said : root.newCount > 0 ? root.newCount + " new" : Notifications.rows.length > 0 ? "All read" : "Nothing new"
                font.pixelSize: Math.round(22 * Appearance.textScale)
                font.weight: Font.DemiBold
                color: root.clearArmed ? Theme.danger : summary.said !== "" ? Theme.success : Theme.text
                elide: Text.ElideRight
            }
            Label {
                id: sumLine
                anchors.top: sumBig.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                text: Notifications.quiet !== "" ? ({
                        "dnd": "Do not disturb is on: cards wait here; critical ones still show",
                        "quiet hours": "Quiet hours until " + Notifications.scheduleTo + ": cards wait here",
                        "full screen": "An app fills the screen: cards wait here"
                    })[Notifications.quiet] || "" : Notifications.rows.length === 0 ? "Cards from apps land here when they leave the corner" : Notifications.rows.length + (Notifications.rows.length === 1 ? " notification" : " notifications") + " from " + root.appCount + (root.appCount === 1 ? " app" : " apps")
                small: true
                color: Theme.subtext
                elide: Text.ElideRight
            }
        }

        // Do not disturb: one switch with the bar's and the menu's.
        ToggleRow {
            id: dndRow
            icon: Status.dnd ? "bell-off" : "bell"
            title: "Do not disturb"
            on: Status.dnd === true
            onFlip: {
                Status.setDnd(!(Status.dnd === true));
                say(Status.dnd ? "On" : "Off");
            }
        }

        // Quiet hours: every day, from and to (24 h).
        ToggleRow {
            id: quietRow
            icon: "moon"
            title: "Quiet hours"
            detail: Notifications.scheduleFrom + " to " + Notifications.scheduleTo
            on: Notifications.scheduleOn
            onFlip: {
                Notifications.setSchedule(!Notifications.scheduleOn, Notifications.scheduleFrom, Notifications.scheduleTo);
                say(Notifications.scheduleOn ? "On" : "Off");
            }
        }
        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 26
            visible: Notifications.scheduleOn
            spacing: 8
            Label {
                text: "From"
                small: true
                color: Theme.muted
            }
            Field {
                id: from
                Layout.preferredWidth: 72
                plain: true
                text: Notifications.scheduleFrom
                placeholder: "22:00"
                onAccepted: {
                    Notifications.setSchedule(true, text.trim(), to.text.trim());
                    quietRow.say("Kept");
                }
            }
            Label {
                text: "to"
                small: true
                color: Theme.muted
            }
            Field {
                id: to
                Layout.preferredWidth: 72
                plain: true
                text: Notifications.scheduleTo
                placeholder: "07:00"
                onAccepted: {
                    Notifications.setSchedule(true, from.text.trim(), text.trim());
                    quietRow.say("Kept");
                }
            }
            Item {
                Layout.fillWidth: true
            }
        }
        Label {
            Layout.fillWidth: true
            Layout.leftMargin: 26
            visible: Notifications.scheduleOn && (Notify.minutesOf(from.text.trim()) < 0 || Notify.minutesOf(to.text.trim()) < 0)
            text: "Write the hours as 22:00 and 07:00."
            small: true
            color: Theme.danger
        }

        ScrollList {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: Notifications.rows.length > 0
            maxHeight: 440
            spacing: 14

            Repeater {
                id: groupRep
                model: root.groups
                ColumnLayout {
                    id: group
                    required property var modelData
                    readonly property bool open: !!root.expanded[modelData.app]
                    readonly property int noteCount: noteRep.count
                    function noteAt(i) {
                        return noteRep.itemAt(i);
                    }
                    width: parent ? parent.width : 0
                    spacing: 2

                    // The app: its mark, its name, how many there are.
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.bottomMargin: 2
                        spacing: 8
                        AppMark {
                            row: group.modelData.rows[0]
                            size: 16
                        }
                        Label {
                            text: group.modelData.app.toUpperCase()
                            small: true
                            font.letterSpacing: 1
                            font.weight: Font.DemiBold
                            color: Theme.muted
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                        }
                        Label {
                            visible: group.modelData.rows.length > 1
                            text: group.modelData.rows.length
                            small: true
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.muted
                        }
                        IconButton {
                            name: "x"
                            size: 12
                            label: "Close every " + group.modelData.app + " notification"
                            onClicked: Notifications.dismissApp(group.modelData.app)
                        }
                    }

                    Repeater {
                        id: noteRep
                        model: group.open ? group.modelData.rows : group.modelData.rows.slice(0, 3)
                        NoteRow {}
                    }

                    PanelRow {
                        id: moreRow
                        readonly property bool isMore: true
                        Layout.fillWidth: true
                        implicitHeight: 32
                        visible: group.modelData.rows.length > 3
                        title: group.open ? "Show fewer" : "Show " + (group.modelData.rows.length - 3) + " more"
                        onActivated: {
                            const e = Object.assign({}, root.expanded);
                            e[group.modelData.app] = !group.open;
                            root.expanded = e;
                        }
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 8
            hints: root.hints
        }
    }

    // One notification: a quiet row, no box (ADR 0200).
    component NoteRow: FocusScope {
        id: note
        required property var modelData
        readonly property bool isNote: true
        readonly property bool selected: activeFocus
        readonly property bool critical: modelData.urgency === 2
        // Its other actions, as words: codes to copy first, then the
        // sender's (no more than three in all).
        readonly property var offers: modelData.codes.map(c => ({
                    text: Notifications.copied === c ? "Copied" : "Copy " + c,
                    code: c
                })).concat(modelData.actions.map(a => ({
                    text: a.text,
                    id: a.id
                }))).slice(0, 3)
        function offer(i) {
            const o = note.offers[i];
            if (!o)
                return;
            if (o.code !== undefined)
                Notifications.copy(o.code);
            else
                Notifications.invoke(note.modelData.key, o.id);
        }
        Layout.fillWidth: true
        implicitHeight: noteCol.implicitHeight + 16
        activeFocusOnTab: true
        Accessible.role: Accessible.ListItem
        Accessible.name: modelData.summary + ". " + modelData.text
        Accessible.focusable: true
        onActiveFocusChanged: if (activeFocus)
            root.chosenKey = modelData.key

        // Nothing moves sideways, and the keyboard stays (ADR 0200).
        Keys.onLeftPressed: event => event.accepted = true
        Keys.onRightPressed: event => event.accepted = true
        Keys.onPressed: event => {
            const k = event.key;
            if (k === Qt.Key_Return || k === Qt.Key_Enter)
                Notifications.activate(note.modelData.key);
            else if ((k === Qt.Key_Delete || k === Qt.Key_Backspace) && (event.modifiers & Qt.ShiftModifier))
                root.closeApp(note, note.modelData.app);
            else if (k === Qt.Key_Delete || k === Qt.Key_Backspace)
                root.close(note, note.modelData.key);
            else if (k >= Qt.Key_1 && k <= Qt.Key_3)
                note.offer(k - Qt.Key_1);
            else
                return;
            event.accepted = true;
        }

        Feel {
            selected: note.selected
            armed: root.clearArmed
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: note.modelData.hasDefault ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: m => {
                note.forceActiveFocus();
                if (m.button === Qt.RightButton)
                    root.close(note, note.modelData.key);
                else
                    Notifications.activate(note.modelData.key);
            }
        }

        ColumnLayout {
            id: noteCol
            x: 0
            y: 8
            width: parent.width
            spacing: 3
            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                // Unread: a small square before the title (red when critical).
                Rectangle {
                    visible: !note.modelData.read || note.critical
                    implicitWidth: 6
                    implicitHeight: 6
                    color: note.critical ? Theme.danger : Theme.accent
                }
                Label {
                    Layout.fillWidth: true
                    text: note.modelData.summary
                    strong: true
                    elide: Text.ElideRight
                    color: note.critical ? Theme.danger : Theme.text
                }
                Label {
                    text: Notify.ago(note.modelData.time, root.now)
                    small: true
                    font.features: {
                        "tnum": 1
                    }
                    color: Theme.muted
                }
            }
            Text {
                Layout.fillWidth: true
                visible: text !== ""
                text: note.modelData.html
                textFormat: Text.StyledText
                wrapMode: Text.Wrap
                maximumLineCount: 3
                elide: Text.ElideRight
                font.family: Theme.font
                font.pixelSize: Math.round(13 * Appearance.textScale)
                color: Theme.subtext
                linkColor: Theme.accent
                onLinkActivated: link => Notifications.openLink(Notify.safeUrl(link))
            }
            // Its actions, as words; 1 to 3 on the keyboard.
            Row {
                Layout.topMargin: 3
                visible: note.offers.length > 0
                spacing: 16
                Repeater {
                    model: note.offers
                    Item {
                        id: act
                        required property var modelData
                        required property int index
                        implicitWidth: actRow.implicitWidth
                        implicitHeight: actRow.implicitHeight
                        Row {
                            id: actRow
                            spacing: 6
                            Label {
                                visible: note.selected
                                text: act.index + 1
                                small: true
                                font.family: Theme.fontMono
                                color: Theme.muted
                            }
                            Label {
                                text: act.modelData.text
                                small: true
                                font.weight: Font.DemiBold
                                color: act.modelData.text === "Copied" ? Theme.success : actMouse.containsMouse ? Theme.text : Theme.accent
                            }
                        }
                        MouseArea {
                            id: actMouse
                            anchors.fill: parent
                            anchors.margins: -4
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: note.offer(act.index)
                        }
                    }
                }
            }
        }
    }

    component ToggleRow: PanelRow {
        property bool on: false
        readonly property bool toggles: true
        signal flip
        Layout.fillWidth: true
        value: on ? "On" : "Off"
        valueColor: on ? Theme.accent : (selected ? Theme.text : Theme.subtext)
        steps: true
        atStart: !on
        atEnd: on
        onStepped: by => {
            if ((by > 0) !== on)
                flip();
        }
        onActivated: flip()
    }
}
