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
// ADR 0335: a card stays until it is closed: right click, its close
// button (shown while the pointer is on the card), its action, or the
// sender closing it; only a transient one goes by itself, with no line
// counting down. Its edge is the windows' border (the theme's inactive
// window colour at the window border's width), the accent while the
// pointer is on it, as a window takes focus; red when critical. Words
// that read right to left are written from the right, in the Persian
// type. Click: the sender's own action. Everything here is also in the
// centre (SUPER+CTRL+I), which the keyboard reaches.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property var shown: onThisScreen ? Notifications.cards.slice(0, 3) : []
    readonly property int waiting: onThisScreen ? Math.max(0, Notifications.cards.length - 3) : 0
    readonly property int barHeight: Layers.bar.height || 34

    WlrLayershell.namespace: "simurvan-notifications"
    WlrLayershell.layer: WlrLayer.Overlay
    // The reply field takes the keyboard only when clicked.
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    exclusionMode: ExclusionMode.Ignore
    anchors.right: true
    anchors.bottom: !Ui.barOnTop
    anchors.top: Ui.barOnTop
    // Clear of the bar wherever it sits (ADR 0282).
    margins.right: Ui.barEdge === "right" ? barHeight + 8 : 8
    margins.bottom: Ui.barEdge === "bottom" ? barHeight + 8 : (Ui.barOnTop ? 0 : 8)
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
        readonly property int life: row ? Notify.timeoutFor(row) : 0

        visible: row !== null
        implicitHeight: body.implicitHeight + 28
        color: Theme.surface
        // The windows' own border (ADR 0335): the inactive window colour at
        // the window border's width, the accent under the pointer, red when
        // critical.
        border.color: critical ? Theme.danger : (hover.hovered ? Theme.accent : Theme.border)
        border.width: Theme.windowBorder
        Behavior on border.color { ColorAnimation { duration: Theme.motion } }
        Accessible.role: Accessible.AlertMessage
        Accessible.name: row ? row.app + ": " + row.summary + ". " + row.text : ""

        opacity: 0
        Component.onCompleted: opacity = 1
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }

        // A transient card goes by itself; the pointer on it or its reply
        // field in use holds it. No line counts it down.
        Timer {
            id: passing
            interval: Math.max(1, card.life)
            running: card.life > 0 && !hover.hovered && !reply.input.activeFocus
            onTriggered: Notifications.expireCard(card.key)
        }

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
                        font.family: Theme.font
                        font.features: { "tnum": 1 }
                        color: Theme.muted
                    }
                    Item { width: parent.width - appName.width - when.width - close.width - 18; height: 1 }
                    // Shown while the pointer is on the card; its place is
                    // kept, so nothing moves when it shows.
                    IconButton {
                        id: close
                        name: "x"
                        size: 14
                        label: "Close"
                        opacity: hover.hovered ? 1 : 0
                        enabled: hover.hovered
                        Behavior on opacity { NumberAnimation { duration: Theme.motion } }
                        onClicked: Notifications.dismiss(card.key)
                    }
                }
                Label {
                    readonly property bool rtl: Notify.rtl(text)
                    width: parent.width
                    visible: text !== ""
                    text: card.row ? card.row.summary : ""
                    strong: true
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    font.family: rtl ? Theme.fontFa : Theme.font
                    horizontalAlignment: rtl ? Text.AlignRight : Text.AlignLeft
                    color: card.critical ? Theme.danger : Theme.text
                }
                Text {
                    readonly property bool rtl: card.row !== null && Notify.rtl(card.row.text)
                    width: parent.width
                    visible: text !== ""
                    text: card.row ? card.row.html : ""
                    textFormat: Text.StyledText
                    wrapMode: Text.Wrap
                    maximumLineCount: 4
                    elide: Text.ElideRight
                    font.family: rtl ? Theme.fontFa : Theme.font
                    // Arabic script reads smaller at one size: a pixel more.
                    font.pixelSize: rtl ? 14 : 13
                    lineHeight: rtl ? 1.15 : 1
                    horizontalAlignment: rtl ? Text.AlignRight : Text.AlignLeft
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
