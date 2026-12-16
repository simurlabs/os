import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import qs.services
import qs.components
import "../services/Notify.js" as Notify

// Notification cards (ADR 0194): on the screen in use, in the corner on the
// bar's side, newest nearest the bar, three at most and a line for the
// rest. A square card: the app's icon, its name and when, the summary, the
// body (bold, italic, links; nothing else is drawn), a code to copy when
// the words say it is a code, the sender's buttons and its reply field.
// A line along the edge runs out with the card's time; hovering holds it.
// Click: the sender's own action; right click: close. Critical cards stay
// until closed, with a red edge. Everything here is also in the centre
// (SUPER+CTRL+I), which the keyboard reaches.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property var shown: onThisScreen ? Notifications.cards.slice(0, 3) : []
    readonly property int waiting: onThisScreen ? Math.max(0, Notifications.cards.length - 3) : 0
    readonly property int barHeight: Layers.bar.height || 40

    WlrLayershell.namespace: "simurvan-notifications"
    WlrLayershell.layer: WlrLayer.Overlay
    // The reply field takes the keyboard only when clicked.
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    exclusionMode: ExclusionMode.Ignore
    anchors.right: true
    anchors.bottom: !Ui.barOnTop
    anchors.top: Ui.barOnTop
    margins.right: 8
    margins.bottom: Ui.barOnTop ? 0 : barHeight + 8
    margins.top: Ui.barOnTop ? barHeight + 8 : 0
    implicitWidth: 380
    implicitHeight: Math.max(1, stack.implicitHeight)
    color: "transparent"
    visible: shown.length > 0
    // Only the cards take the pointer; the rest of the corner is the desktop's.
    mask: Region { item: stack }

    Column {
        id: stack
        width: parent.width
        spacing: 8
        // Newest nearest the bar: at the bottom when the bar is at the bottom.
        readonly property var order: Ui.barOnTop ? win.shown : win.shown.slice().reverse()

        Rectangle {
            visible: win.waiting > 0 && !Ui.barOnTop
            width: parent.width
            height: 28
            color: Theme.surface
            border.color: Theme.border
            border.width: Theme.borderWidth
            Label {
                anchors.centerIn: parent
                text: win.waiting + " more in Notifications · SUPER+CTRL+I"
                small: true
                color: Theme.subtext
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Ui.open("notifications") }
        }

        Repeater {
            model: stack.order
            Toast {
                required property int modelData
                key: modelData
                width: stack.width
            }
        }

        Rectangle {
            visible: win.waiting > 0 && Ui.barOnTop
            width: parent.width
            height: 28
            color: Theme.surface
            border.color: Theme.border
            border.width: Theme.borderWidth
            Label {
                anchors.centerIn: parent
                text: win.waiting + " more in Notifications · SUPER+CTRL+I"
                small: true
                color: Theme.subtext
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Ui.open("notifications") }
        }
    }

    component Toast: Rectangle {
        id: card
        property int key: -1
        readonly property var row: Notifications.find(key)
        readonly property bool critical: !!row && row.urgency === 2
        readonly property int life: row ? Notify.timeoutFor(row) : 5000
        // 1 when it arrives, 0 when its time is up.
        property real remaining: 1

        visible: row !== null
        implicitHeight: body.implicitHeight + 28
        color: Theme.surface
        border.color: critical ? Theme.danger : Theme.border
        border.width: Theme.borderWidth
        Accessible.role: Accessible.AlertMessage
        Accessible.name: row ? row.app + ": " + row.summary + ". " + row.text : ""

        opacity: 0
        Component.onCompleted: opacity = 1
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }

        NumberAnimation on remaining {
            id: countdown
            running: card.life > 0 && !hover.hovered && !reply.input.activeFocus
            from: 1
            to: 0
            duration: card.life
            onFinished: if (card.remaining <= 0) Notifications.expireCard(card.key)
        }
        onLifeChanged: { remaining = 1; countdown.restart(); }

        HoverHandler { id: hover }
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            onClicked: m => {
                if (m.button === Qt.RightButton) Notifications.dismiss(card.key);
                else Notifications.activate(card.key);
            }
        }

        // The urgency edge: saffron, red for critical, quiet for low.
        Rectangle {
            width: 2
            height: parent.height
            color: card.critical ? Theme.danger : (card.row && card.row.urgency === 0 ? Theme.border : Theme.accent)
        }
        // The time left, along the edge on the bar's side.
        Rectangle {
            visible: card.life > 0
            x: 2
            y: Ui.barOnTop ? 0 : parent.height - height
            height: 2
            width: (parent.width - 2) * card.remaining
            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.55)
        }

        Item {
            id: body
            x: 16
            y: 14
            width: parent.width - 32
            implicitHeight: col.implicitHeight

            AppMark {
                id: mark
                row: card.row
                size: 32
            }
            Column {
                id: col
                anchors.left: mark.right
                anchors.leftMargin: 12
                anchors.right: parent.right
                spacing: 4

                Row {
                    width: parent.width
                    spacing: 6
                    Label {
                        id: appName
                        text: card.row ? card.row.app : ""
                        small: true
                        color: Theme.subtext
                        width: Math.min(implicitWidth, parent.width - when.width - close.width - 12)
                        elide: Text.ElideRight
                    }
                    Label {
                        id: when
                        text: card.row ? Notify.ago(card.row.time, Date.now()) : ""
                        small: true
                        font.family: Theme.fontMono
                        color: Theme.muted
                    }
                    Item { width: parent.width - appName.width - when.width - close.width - 18; height: 1 }
                    IconButton {
                        id: close
                        name: "x"
                        size: 14
                        label: "Close"
                        onClicked: Notifications.dismiss(card.key)
                    }
                }
                Label {
                    width: parent.width
                    visible: text !== ""
                    text: card.row ? card.row.summary : ""
                    strong: true
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    color: card.critical ? Theme.danger : Theme.text
                }
                Text {
                    width: parent.width
                    visible: text !== ""
                    text: card.row ? card.row.html : ""
                    textFormat: Text.StyledText
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    font.family: Theme.font
                    font.pixelSize: 13
                    color: Theme.subtext
                    linkColor: Theme.accent
                    onLinkActivated: link => Notifications.openLink(Notify.safeUrl(link))
                }
                // A code to copy, then the sender's own buttons.
                Flow {
                    width: parent.width
                    spacing: 6
                    visible: card.row !== null && (card.row.codes.length > 0 || card.row.actions.length > 0)
                    topPadding: 4
                    Repeater {
                        model: card.row ? card.row.codes : []
                        Button {
                            required property string modelData
                            icon: Notifications.copied === modelData ? "check" : "clipboard"
                            text: Notifications.copied === modelData ? "Copied" : "Copy " + modelData
                            primary: true
                            onClicked: Notifications.copy(modelData)
                        }
                    }
                    Repeater {
                        model: card.row ? card.row.actions.slice(0, 3) : []
                        Button {
                            required property var modelData
                            text: modelData.text
                            onClicked: Notifications.invoke(card.key, modelData.id)
                        }
                    }
                }
                Field {
                    id: reply
                    width: parent.width
                    visible: card.row !== null && card.row.reply !== ""
                    placeholder: card.row ? card.row.reply : ""
                    onAccepted: Notifications.reply(card.key, text)
                }
            }
        }
    }
}
