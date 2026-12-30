import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../../services/ChannelLogic.js" as Logic

// Channel, a page of the menu (ADR 0374): Stable, Release candidate and
// Edge, each its icon and name, the one followed ticked; nothing more on
// the rows (Saman, 2026-12-30). Enter opens a channel's box under it: the
// version it serves and what choosing it does here, read before anything
// changes (`simurvan channel peek`). A newer version: Switch and update,
// one password, and the Updates panel shows the update. A channel behind
// this machine: Switch only, and nothing installed is taken back; the
// machine moves on when that channel reaches it. The work is
// services/Channel.qml and Updates; this page runs nothing itself.
//
// Keys (ADR 0255): Up and Down (J, K, Tab) walk the rows and a box's
// buttons; Enter or Space opens a box or presses; Backspace closes the
// box, then goes back; Esc closes the menu (ADR 0342).
FocusScope {
    id: root
    Soon { id: soon }
    implicitHeight: col.implicitHeight
    signal back

    // The channel whose box is open, "" for none.
    property string box: ""
    property string at: ""

    readonly property var rows: [
        { id: "stable", title: "Stable", icon: "shield-check" },
        { id: "rc", title: "Release candidate", icon: "flask" },
        { id: "edge", title: "Edge", icon: "zap" }
    ]

    Component.onCompleted: {
        Channel.error = "";
        Channel.refresh();
        soon.call(root.refind);
    }

    function toggle(id) {
        root.box = root.box === id ? "" : id;
        root.at = id;
        if (root.box !== "")
            Channel.peek(id);
        soon.call(root.refind);
    }
    function indexOf(id) {
        return root.rows.findIndex(r => r.id === id);
    }
    // The keys on the box's first button once it has one, else on the row.
    function refind() {
        const it = rowsRep.itemAt(Math.max(0, root.indexOf(root.at || Channel.channel)));
        if (!it)
            return root.forceActiveFocus();
        if (it.opened && it.firstButton())
            it.firstButton().forceActiveFocus();
        else
            it.head.forceActiveFocus();
    }
    Connections {
        target: Channel
        function onPeekedChanged() {
            soon.call(root.refind);
        }
        function onFollowed(id) {
            root.box = "";
            soon.call(root.refind);
        }
    }
    function choose(id, then) {
        if (then === "newer") {
            // One password for both: the channel, then the update,
            // watched on the Updates panel (ADR 0338).
            // Started before the panel opens, so the panel's own check
            // never gets there first; asked during a check it waits for
            // it and starts after (Updates.queued).
            Updates.update(id);
            Ui.launcherOpen = false;
            Ui.open("updates");
        } else
            Channel.follow(id);
    }

    function move(forward) {
        const cur = root.Window.activeFocusItem;
        const next = cur ? cur.nextItemInFocusChain(forward) : null;
        if (next && root.holds(next))
            next.forceActiveFocus();
    }
    function holds(item) {
        for (let p = item; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    Keys.onPressed: event => {
        Ui.key(event, true);
        const k = event.key;
        Ui.keysShown = true;
        if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Backspace) {
            if (root.box !== "") {
                root.box = "";
                soon.call(root.refind);
            } else
                root.back();
        } else if (k === Qt.Key_Down || k === Qt.Key_J)
            move(true);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            move(false);
        else
            return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 2

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 2
            title: "Channel"
            showBack: true
            onBack: root.back()
        }

        Repeater {
            id: rowsRep
            model: root.rows
            ColumnLayout {
                id: rowBox
                required property var modelData
                readonly property bool opened: root.box === modelData.id
                readonly property bool here: Channel.channel === modelData.id
                readonly property var p: opened && Channel.peekId === modelData.id ? Channel.peeked : ({})
                readonly property var say: Logic.box(modelData.id, here, p, Channel.peeking)
                readonly property alias head: head
                function firstButton() {
                    return goButton.visible ? goButton : cancelButton.visible ? cancelButton : null;
                }
                Layout.fillWidth: true
                spacing: 2

                AppRow {
                    id: head
                    Layout.fillWidth: true
                    icon: rowBox.modelData.icon
                    title: rowBox.modelData.title
                    current: rowBox.here
                    open: rowBox.opened
                    busy: Channel.setting && root.at === rowBox.modelData.id
                    onActivated: root.toggle(rowBox.modelData.id)
                    onActiveFocusChanged: if (activeFocus)
                        root.at = rowBox.modelData.id
                }

                // The box: what this channel gives, and what choosing it does.
                Rectangle {
                    Layout.fillWidth: true
                    Layout.leftMargin: 28
                    Layout.bottomMargin: 6
                    visible: rowBox.opened
                    implicitHeight: boxCol.implicitHeight + 24
                    radius: Theme.radiusSmall
                    color: Theme.raised
                    ColumnLayout {
                        id: boxCol
                        x: 12
                        y: 12
                        width: parent.width - 24
                        spacing: 6
                        Label {
                            Layout.fillWidth: true
                            text: rowBox.say.head
                            wrapMode: Text.Wrap
                            color: Theme.text
                        }
                        Repeater {
                            model: rowBox.say.lines
                            Label {
                                required property string modelData
                                Layout.fillWidth: true
                                text: modelData
                                small: true
                                wrapMode: Text.Wrap
                                color: Theme.subtext
                            }
                        }
                        Label {
                            Layout.fillWidth: true
                            visible: Channel.error !== "" && rowBox.opened
                            text: Channel.error
                            small: true
                            wrapMode: Text.Wrap
                            color: Theme.danger
                        }
                        RowLayout {
                            Layout.alignment: Qt.AlignRight
                            Layout.topMargin: 4
                            spacing: 8
                            visible: rowBox.say.go !== ""
                            Button {
                                id: cancelButton
                                text: "Cancel"
                                onClicked: root.toggle(rowBox.modelData.id)
                            }
                            Button {
                                id: goButton
                                primary: true
                                text: rowBox.say.go
                                onClicked: root.choose(rowBox.modelData.id, rowBox.p.then)
                            }
                        }
                    }
                }
            }
        }
    }
}
