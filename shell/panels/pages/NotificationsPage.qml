import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "../../services/Notify.js" as Notify

// The notification centre (ADR 0194): SUPER+CTRL+I, the bar's bell, or
// the menu. Every notification since the shell started (and the last 100
// before), grouped by app, newest first; do not disturb and the daily
// quiet hours on top. Up/Down move, Enter does the notification's own
// action, Delete closes it, Esc closes the centre. What it shows is read
// when the centre closes.
FocusScope {
    id: root
    property Item first: dnd
    readonly property int preferredWidth: 440
    implicitHeight: col.implicitHeight
    readonly property var groups: Notify.groups(Notifications.rows)
    // Apps opened past their first three.
    property var expanded: ({})
    property double now: Date.now()
    Timer { interval: 30000; repeat: true; running: true; onTriggered: root.now = Date.now() }

    // Cards on the screen are in here too: they leave the corner.
    Component.onCompleted: Notifications.cards = []
    Component.onDestruction: Notifications.markAllRead()

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 10

        PageHeader {
            Layout.fillWidth: true
            title: "Notifications"
            onBack: Ui.back()
            Button {
                visible: Notifications.rows.length > 0
                text: "Clear all"
                icon: "x"
                onClicked: Notifications.clearAll()
            }
        }

        // Do not disturb: one switch with the bar's and the menu's.
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            Icon { name: Status.dnd ? "bell-off" : "bell"; size: 16; color: Status.dnd ? Theme.accent : Theme.subtext }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                Label { text: "Do not disturb"; strong: true }
                Label {
                    Layout.fillWidth: true
                    small: true
                    color: Theme.subtext
                    text: ({ "dnd": "On: cards wait here; critical ones still show",
                             "quiet hours": "Quiet hours until " + Notifications.scheduleTo + ": cards wait here",
                             "full screen": "An app fills the screen: cards wait here" })[Notifications.quiet] || "Off: cards show in the corner"
                }
            }
            Toggle {
                id: dnd
                on: Status.dnd === true
                label: "Do not disturb"
                onToggled: Status.setDnd(!(Status.dnd === true))
            }
        }

        // Quiet hours: every day, from and to (24 h).
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            Icon { name: "moon"; size: 16; color: Notifications.scheduleOn ? Theme.accent : Theme.subtext }
            Label { text: "Quiet hours"; strong: true; Layout.fillWidth: true }
            Field {
                id: from
                Layout.preferredWidth: 72
                plain: true
                text: Notifications.scheduleFrom
                placeholder: "22:00"
                onAccepted: Notifications.setSchedule(Notifications.scheduleOn, text.trim(), to.text.trim())
            }
            Label { text: "to"; color: Theme.subtext }
            Field {
                id: to
                Layout.preferredWidth: 72
                plain: true
                text: Notifications.scheduleTo
                placeholder: "07:00"
                onAccepted: Notifications.setSchedule(Notifications.scheduleOn, from.text.trim(), text.trim())
            }
            Toggle {
                on: Notifications.scheduleOn
                label: "Quiet hours"
                onToggled: Notifications.setSchedule(!Notifications.scheduleOn, from.text.trim(), to.text.trim())
            }
        }
        Label {
            Layout.fillWidth: true
            visible: Notify.minutesOf(from.text.trim()) < 0 || Notify.minutesOf(to.text.trim()) < 0
            text: "Write the hours as 22:00 and 07:00."
            small: true
            color: Theme.danger
        }

        Rectangle { Layout.fillWidth: true; height: Theme.borderWidth; color: Theme.border }

        // Nothing here.
        ColumnLayout {
            Layout.fillWidth: true
            Layout.topMargin: 12
            Layout.bottomMargin: 12
            visible: Notifications.rows.length === 0
            spacing: 6
            Icon { Layout.alignment: Qt.AlignHCenter; name: "bell"; size: 22; color: Theme.muted }
            Label { Layout.alignment: Qt.AlignHCenter; text: "Nothing new"; color: Theme.subtext }
        }

        ScrollList {
            Layout.fillWidth: true
            visible: Notifications.rows.length > 0
            maxHeight: 460
            spacing: 12

            Repeater {
                model: root.groups
                ColumnLayout {
                    id: group
                    required property var modelData
                    readonly property bool open: !!root.expanded[modelData.app]
                    width: parent ? parent.width : 0
                    spacing: 6

                    // The app: its mark, its name, how many unread, close all of it.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8
                        AppMark { row: group.modelData.rows[0]; size: 18 }
                        Label { text: group.modelData.app; strong: true; small: true; color: Theme.subtext; Layout.fillWidth: true; elide: Text.ElideRight }
                        Rectangle {
                            visible: group.modelData.unread > 0
                            width: unreadText.implicitWidth + 10
                            height: 18
                            color: Theme.accentSoft
                            Label { id: unreadText; anchors.centerIn: parent; text: Notify.countLabel(group.modelData.unread); small: true; font.family: Theme.fontMono; color: Theme.accent }
                        }
                        IconButton { name: "x"; size: 14; label: "Close every " + group.modelData.app + " notification"; onClicked: Notifications.dismissApp(group.modelData.app) }
                    }

                    Repeater {
                        model: group.open ? group.modelData.rows : group.modelData.rows.slice(0, 3)
                        Item {
                            id: item
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: itemCol.implicitHeight + 20
                            activeFocusOnTab: true
                            Accessible.role: Accessible.ListItem
                            Accessible.name: modelData.summary + ". " + modelData.text
                            Keys.onPressed: event => {
                                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) Notifications.activate(modelData.key);
                                else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) Notifications.dismiss(modelData.key);
                                else return;
                                event.accepted = true;
                            }

                            Rectangle {
                                anchors.fill: parent
                                color: itemMouse.containsMouse || item.activeFocus ? Theme.raised : "transparent"
                                border.color: item.activeFocus ? Theme.accent : Theme.border
                                border.width: Theme.borderWidth
                            }
                            MouseArea {
                                id: itemMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: item.modelData.hasDefault ? Qt.PointingHandCursor : Qt.ArrowCursor
                                onClicked: m => {
                                    if (m.button === Qt.RightButton) Notifications.dismiss(item.modelData.key);
                                    else Notifications.activate(item.modelData.key);
                                }
                            }
                            ColumnLayout {
                                id: itemCol
                                x: 12
                                y: 10
                                width: parent.width - 24
                                spacing: 3
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    // Unread: a small square before the title (red when critical).
                                    Rectangle {
                                        visible: !item.modelData.read || item.modelData.urgency === 2
                                        implicitWidth: 6
                                        implicitHeight: 6
                                        color: item.modelData.urgency === 2 ? Theme.danger : Theme.accent
                                    }
                                    Label {
                                        Layout.fillWidth: true
                                        text: item.modelData.summary
                                        strong: true
                                        elide: Text.ElideRight
                                        color: item.modelData.urgency === 2 ? Theme.danger : Theme.text
                                    }
                                    Label { text: Notify.ago(item.modelData.time, root.now); small: true; font.family: Theme.fontMono; color: Theme.muted }
                                    IconButton { name: "x"; size: 12; label: "Close"; onClicked: Notifications.dismiss(item.modelData.key) }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    visible: text !== ""
                                    text: item.modelData.html
                                    textFormat: Text.StyledText
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 3
                                    elide: Text.ElideRight
                                    font.family: Theme.font
                                    font.pixelSize: 13
                                    color: Theme.subtext
                                    linkColor: Theme.accent
                                    onLinkActivated: link => Notifications.openLink(Notify.safeUrl(link))
                                }
                                Flow {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    visible: item.modelData.codes.length > 0 || item.modelData.actions.length > 0
                                    Repeater {
                                        model: item.modelData.codes
                                        Button {
                                            required property string modelData
                                            icon: Notifications.copied === modelData ? "check" : "clipboard"
                                            text: Notifications.copied === modelData ? "Copied" : "Copy " + modelData
                                            primary: true
                                            onClicked: Notifications.copy(modelData)
                                        }
                                    }
                                    Repeater {
                                        model: item.modelData.actions.slice(0, 3)
                                        Button {
                                            required property var modelData
                                            text: modelData.text
                                            onClicked: Notifications.invoke(item.modelData.key, modelData.id)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        visible: group.modelData.rows.length > 3
                        text: group.open ? "Show fewer" : "Show " + (group.modelData.rows.length - 3) + " more"
                        onClicked: {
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
            Layout.topMargin: 4
            hints: [["↑↓", "Move"], ["Enter", "Open"], ["Del", "Close"], ["Esc", "Leave"]]
        }
    }
}
