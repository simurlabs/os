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
    // One deck per app (ADR 0335), newest first; three decks at most, and a
    // line for the cards of the rest.
    readonly property var allDecks: onThisScreen ? Notify.decks(Notifications.cards.map(k => Notifications.find(k)).filter(r => r !== null)) : []
    readonly property var shown: allDecks.slice(0, 3)
    readonly property int waiting: allDecks.slice(3).reduce((n, d) => n + d.keys.length, 0)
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
    // The corner's whole height, whatever the cards take (ADR 0335): a
    // window that grew with its cards would move its own corner under a
    // still pointer, and a deck sliding open could not tell which card the
    // pointer is on. Only the cards take the pointer (the mask below).
    implicitHeight: Math.max(1, modelData.height - barHeight - 24)
    color: "transparent"
    visible: shown.length > 0
    // Only the cards take the pointer; the rest of the corner is the desktop's.
    mask: Region { item: stack }

    Column {
        id: stack
        width: parent.width
        y: Ui.barOnTop ? 0 : parent.height - height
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
            Deck {
                required property var modelData
                keys: modelData.keys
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

    // An app's cards (ADR 0335). Two or fewer stand one above the other.
    // More are laid one on another: the newest in front, two edges behind
    // it, away from the bar. The pointer on the deck opens it, each card
    // sliding out to its place; off the deck, after a moment, they slide
    // back under the newest, as a drawer closes.
    component Deck: Item {
        id: deck
        required property var keys
        readonly property int n: keys.length
        readonly property bool stacked: n > 2
        property bool open: false
        readonly property bool closed: stacked && !open
        readonly property int peek: 8
        readonly property int gap: 8
        readonly property real frontHeight: rep.count > 0 && rep.itemAt(0) ? rep.itemAt(0).implicitHeight : 0
        // Where card i stands, from the bar's side: under the front when
        // closed, else after the cards before it.
        // Whether a point in the window falls on the card at (x, y) here.
        function inside(p, cx, cy, cw, ch) {
            const ox = stack.x + deck.x + cx, oy = stack.y + deck.y + cy;
            return p.x >= ox && p.x < ox + cw && p.y >= oy && p.y < oy + ch;
        }
        function offsetOf(i) {
            if (deck.closed)
                return Math.min(i, 2) * deck.peek;
            let y = 0;
            for (let j = 0; j < i && j < rep.count; j++) {
                const it = rep.itemAt(j);
                y += (it ? it.implicitHeight : 0) + deck.gap;
            }
            return y;
        }
        implicitHeight: {
            if (rep.count === 0)
                return 0;
            if (deck.closed)
                return deck.frontHeight + (Math.min(deck.n, 3) - 1) * deck.peek;
            const last = rep.itemAt(rep.count - 1);
            return deck.offsetOf(rep.count - 1) + (last ? last.implicitHeight : 0);
        }
        height: implicitHeight
        Behavior on height {
            NumberAnimation { duration: Theme.motion * 2; easing.type: Easing.OutCubic }
        }

        // The one pointer handler of the deck: it opens a stacked deck, and
        // each card reads from it whether it is the one pointed at.
        HoverHandler {
            id: over
            onHoveredChanged: {
                if (!deck.stacked)
                    return;
                if (hovered) {
                    shut.stop();
                    deck.open = true;
                } else {
                    shut.restart();
                }
            }
        }
        // A moment before closing, so crossing the gap between two cards
        // never shuts the drawer.
        Timer {
            id: shut
            interval: 350
            onTriggered: deck.open = false
        }
        onStackedChanged: if (!stacked) open = false

        Repeater {
            id: rep
            model: deck.keys
            Toast {
                required property int modelData
                required property int index
                key: modelData
                tucked: deck.closed && index > 0
                more: index === 0 && deck.closed ? deck.n - 1 : 0
                z: -index
                width: deck.width - (deck.closed ? Math.min(index, 2) * 16 : 0)
                x: (deck.width - width) / 2
                height: tucked ? deck.frontHeight : implicitHeight
                hiddenUnder: deck.closed && index > 2
                // In the window's own coordinates: the pointer there does not
                // move when the deck grows, the deck's own corner does.
                pointed: over.hovered && !tucked && !hiddenUnder && deck.inside(over.point.scenePosition, x, y, width, height)
                readonly property real offset: deck.offsetOf(index)
                y: Ui.barOnTop ? offset : deck.height - offset - height
                Behavior on y {
                    NumberAnimation { duration: Theme.motion * 2; easing.type: Easing.OutCubic }
                }
                Behavior on width {
                    NumberAnimation { duration: Theme.motion * 2; easing.type: Easing.OutCubic }
                }
            }
        }
    }

    component Toast: Rectangle {
        id: card
        property int key: -1
        readonly property var row: Notifications.find(key)
        readonly property bool critical: !!row && row.urgency === 2
        readonly property int life: row ? Notify.timeoutFor(row) : 0
        // Under the front card of a closed deck: only its edge shows.
        property bool tucked: false
        // On the front card of a closed deck: how many lie under it.
        property int more: 0
        clip: true

        visible: row !== null
        implicitHeight: body.implicitHeight + 28
        color: Theme.surface
        // The windows' own border (ADR 0335): the inactive window colour at
        // the window border's width, the accent under the pointer, red when
        // critical.
        border.color: critical ? Theme.danger : (card.pointed ? Theme.accent : Theme.border)
        border.width: Theme.windowBorder
        Behavior on border.color { ColorAnimation { duration: Theme.motion } }
        Accessible.role: Accessible.AlertMessage
        Accessible.name: row ? row.app + ": " + row.summary + ". " + row.text : ""

        // Fades in when it comes; a card past the third under a closed deck
        // is not drawn.
        property bool hiddenUnder: false
        property real came: 0
        opacity: card.hiddenUnder ? 0 : card.came
        Component.onCompleted: came = 1
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }

        // A transient card goes by itself; the pointer on it or its reply
        // field in use holds it. No line counts it down.
        Timer {
            id: passing
            interval: Math.max(1, card.life)
            running: card.life > 0 && !card.pointed && !reply.input.activeFocus
            onTriggered: Notifications.expireCard(card.key)
        }

        // Whether the pointer is on this card, from its deck (ADR 0335):
        // read against where the card is now, so a card sliding out from
        // under the pointer stops being the one pointed at.
        property bool pointed: false
        MouseArea {
            anchors.fill: parent
            enabled: !card.tucked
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
            opacity: card.tucked ? 0 : 1
            Behavior on opacity {
                NumberAnimation { duration: Theme.motion }
            }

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
                        width: Math.min(implicitWidth, parent.width - when.width - close.width - (moreLabel.visible ? moreLabel.width + 6 : 0) - 12)
                        elide: Text.ElideRight
                    }
                    Label {
                        id: moreLabel
                        visible: card.more > 0
                        text: card.more + " more"
                        small: true
                        color: Theme.accent
                    }
                    Label {
                        id: when
                        text: card.row ? Notify.ago(card.row.time, Date.now()) : ""
                        small: true
                        font.family: Theme.font
                        font.features: { "tnum": 1 }
                        color: Theme.muted
                    }
                    Item { width: parent.width - appName.width - when.width - close.width - (moreLabel.visible ? moreLabel.width + 6 : 0) - 18; height: 1 }
                    // Shown while the pointer is on the card; its place is
                    // kept, so nothing moves when it shows.
                    IconButton {
                        id: close
                        name: "x"
                        size: 14
                        label: "Close"
                        opacity: card.pointed ? 1 : 0
                        enabled: card.pointed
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
