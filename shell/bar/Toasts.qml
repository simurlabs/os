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
    // line for the cards of the rest. The decks live in a list model kept
    // in step with the cards (Notify.syncList): a deck or a card already
    // shown keeps its delegate when others come, go or change, so a reply
    // being typed is never lost to another app's update.
    property int waiting: 0
    // The one deck open (its app), and the deck whose reply has the keys.
    property string openApp: ""
    property string heldBy: ""
    ListModel { id: deckModel }
    function syncDecks() {
        const all = win.onThisScreen ? Notify.decks(Notifications.cards.map(k => Notifications.find(k)).filter(r => r !== null)) : [];
        const shown = all.slice(0, 3);
        win.waiting = all.slice(3).reduce((n, d) => n + d.keys.length, 0);
        // Newest nearest the bar: at the bottom when the bar is at the bottom.
        const order = Ui.barOnTop ? shown : shown.slice().reverse();
        Notify.syncList(deckModel, order.map(d => ({ app: d.app, keys: d.keys.join(",") })), "app");
        // A deck that left takes its open drawer and its hold with it.
        if (win.openApp !== "" && !shown.some(d => d.app === win.openApp))
            win.openApp = "";
        if (win.heldBy !== "" && !shown.some(d => d.app === win.heldBy))
            win.heldBy = "";
    }
    Connections {
        target: Notifications
        function onCardsChanged() { win.syncDecks(); }
        function onRowsChanged() { win.syncDecks(); }
    }
    Connections {
        target: Ui
        function onBarOnTopChanged() { win.syncDecks(); }
    }
    onOnThisScreenChanged: syncDecks()
    Component.onCompleted: syncDecks()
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
    visible: deckModel.count > 0
    // Only the cards take the pointer; the rest of the corner is the desktop's.
    mask: Region { item: stack }

    Column {
        id: stack
        width: parent.width
        y: Ui.barOnTop ? 0 : parent.height - height
        spacing: 8
        // Which decks are drawn: as many as fit the window at rest, from the
        // bar outward, the deck whose reply has the keys first (ADR 0336).
        // The rest are counted in the line to the centre; they keep their
        // delegates, hidden, so nothing in them is made again. A deck's rest
        // height never depends on any deck being open or drawn, so this
        // never waits on itself.
        readonly property var fitted: {
            const items = [];
            for (let i = 0; i < decksRep.count; i++) {
                const d = decksRep.itemAt(i);
                if (d)
                    items.push(d);
            }
            const order = Ui.barOnTop ? items : items.reverse();
            const held = order.findIndex(d => d.app === win.heldBy);
            if (held > 0)
                order.unshift(order.splice(held, 1)[0]);
            const pass = reserve => {
                const set = {};
                let used = 0, n = 0;
                for (const d of order) {
                    const need = d.restHeight + (n > 0 ? stack.spacing : 0);
                    if (n > 0 && used + need > win.height - reserve)
                        break;
                    set[d.app] = true;
                    used += need;
                    n++;
                }
                return { set: set, all: n === order.length };
            };
            const line = stack.lineHeight + stack.spacing;
            const first = pass(win.waiting > 0 ? line : 0);
            return first.all || win.waiting > 0 ? first.set : pass(line).set;
        }
        // Cards of the decks not drawn.
        readonly property int spareCards: {
            let n = 0;
            for (let i = 0; i < decksRep.count; i++) {
                const d = decksRep.itemAt(i);
                if (d && d.spare)
                    n += d.n;
            }
            return n;
        }
        readonly property int moreCount: win.waiting + spareCards
        readonly property int lineHeight: 28
        // The height the drawn decks take at rest, which an open deck reads
        // to know the room it has.
        readonly property real restTotal: {
            let t = 0;
            for (let i = 0; i < decksRep.count; i++) {
                const d = decksRep.itemAt(i);
                t += d && !d.spare ? d.restHeight + stack.spacing : 0;
            }
            return t;
        }

        Rectangle {
            visible: stack.moreCount > 0 && !Ui.barOnTop
            width: parent.width
            height: stack.lineHeight
            color: Theme.surface
            Label {
                anchors.centerIn: parent
                text: stack.moreCount + " more in Notifications · SUPER+CTRL+I"
                small: true
                color: Theme.subtext
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Ui.open("notifications") }
        }

        Repeater {
            id: decksRep
            model: deckModel
            Deck {
                width: stack.width
                // The window's height less what the other decks and the line
                // for the rest take at rest.
                room: win.height - (stack.restTotal - restHeight - stack.spacing) - (stack.moreCount > 0 ? stack.lineHeight + stack.spacing : 0)
                // No room at rest: hidden, counted in the line (ADR 0336).
                spare: stack.fitted[app] !== true
                visible: !spare
            }
        }

        Rectangle {
            visible: stack.moreCount > 0 && Ui.barOnTop
            width: parent.width
            height: stack.lineHeight
            color: Theme.surface
            Label {
                anchors.centerIn: parent
                text: stack.moreCount + " more in Notifications · SUPER+CTRL+I"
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
        required property string app
        required property string keys
        // The most this deck may take when open.
        property real room: 0
        property bool spare: false
        readonly property var keyList: keys === "" ? [] : keys.split(",").map(Number)
        readonly property int n: keyList.length
        readonly property bool stacked: n > 2
        // One drawer at a time (the window's `openApp`), so the room an
        // open deck counts on, the window less the others at rest, is
        // always there.
        readonly property bool open: win.openApp === deck.app
        readonly property bool closed: stacked && !open
        readonly property int peek: 8
        readonly property int gap: 8
        readonly property int lineHeight: 28
        ListModel { id: cardModel }
        function syncCards() {
            Notify.syncList(cardModel, deck.keyList.map(k => ({ card: k })), "card");
        }
        onKeyListChanged: syncCards()
        Component.onCompleted: syncCards()

        function heightOf(i) {
            const it = rep.itemAt(i);
            return it ? it.implicitHeight : 0;
        }
        readonly property real frontHeight: rep.count > 0 ? heightOf(0) : 0
        // Every card one after another, and at rest (closed, or two cards).
        readonly property real fullHeight: {
            let y = 0;
            for (let j = 0; j < rep.count; j++)
                y += deck.heightOf(j) + (j > 0 ? deck.gap : 0);
            return y;
        }
        readonly property real restHeight: rep.count === 0 ? 0 : (deck.stacked ? deck.frontHeight + (Math.min(deck.n, 3) - 1) * deck.peek : deck.fullHeight)
        // Open, the cards that fit in the room, newest first; the rest are
        // in the centre, which the line at the deck's far end opens. Never
        // fewer than the newest.
        // The card whose reply has the keys, or -1.
        readonly property int replyIndex: {
            for (let j = 0; j < rep.count; j++) {
                const it = rep.itemAt(j);
                if (it && it.replying)
                    return j;
            }
            return -1;
        }
        // Out of the closed stack, the cards that fit in the room, newest
        // first, whether the deck is open or two cards at rest (ADR 0336);
        // the rest are in the centre, which the line at the deck's far end
        // opens. The card being answered is always kept (`keep`), the
        // cards before it giving way; never fewer than one card.
        readonly property int fits: {
            if (deck.closed || deck.fullHeight <= deck.room)
                return rep.count;
            const count = space => {
                let y = 0, k = 0;
                for (let j = 0; j < rep.count; j++) {
                    const h = deck.heightOf(j) + (j > 0 ? deck.gap : 0);
                    if (y + h > space)
                        break;
                    y += h;
                    k++;
                }
                return k;
            };
            const space = deck.room - deck.lineHeight - deck.gap;
            const k = count(space);
            if (deck.replyIndex >= k)
                return Math.min(count(space - deck.heightOf(deck.replyIndex) - deck.gap), deck.replyIndex);
            return Math.max(1, k);
        }
        readonly property int keep: deck.replyIndex >= deck.fits ? deck.replyIndex : -1
        function isShown(i) {
            return deck.closed || i < deck.fits || i === deck.keep;
        }
        readonly property int shownCount: deck.closed ? rep.count : deck.fits + (deck.keep >= 0 ? 1 : 0)
        readonly property bool overflows: !deck.closed && deck.shownCount < rep.count

        // Whether a point in the window falls on the card at (x, y) here.
        function inside(p, cx, cy, cw, ch) {
            const ox = stack.x + deck.x + cx, oy = stack.y + deck.y + cy;
            return p.x >= ox && p.x < ox + cw && p.y >= oy && p.y < oy + ch;
        }
        // Where card i stands, from the bar's side: under the front when
        // closed; else after the cards before it, a card past the room
        // under the last that fits.
        function offsetOf(i) {
            if (deck.closed)
                return Math.min(i, 2) * deck.peek;
            // After the shown cards before it; a card not shown lies under
            // the last shown one before it.
            let y = 0, last = 0;
            for (let j = 0; j < i && j < rep.count; j++) {
                if (deck.isShown(j)) {
                    last = y;
                    y += deck.heightOf(j) + deck.gap;
                }
            }
            return deck.isShown(i) ? y : last;
        }
        implicitHeight: {
            if (rep.count === 0)
                return 0;
            if (deck.closed)
                return deck.restHeight;
            const last = deck.keep >= 0 ? deck.keep : deck.fits - 1;
            return deck.offsetOf(last) + deck.heightOf(last) + (deck.overflows ? deck.gap + deck.lineHeight : 0);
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
                if (hovered) {
                    shut.stop();
                    deck.tryOpen();
                } else if (deck.open) {
                    shut.restart();
                }
            }
        }
        // Opening this deck shuts any other at once, unless a reply is being
        // typed in the other: then this one stays closed (its front card
        // still in reach) until the reply is done.
        function tryOpen() {
            if (!deck.stacked || deck.open)
                return;
            if (win.heldBy !== "" && win.heldBy === win.openApp)
                return;
            win.openApp = deck.app;
        }
        // A moment before closing, so crossing the gap between two cards
        // never shuts the drawer.
        Timer {
            id: shut
            interval: 350
            onTriggered: if (deck.open && !deck.replying) win.openApp = ""
        }
        // A reply being typed in one of its cards holds the deck open, so
        // the field never fades away under the keys, and holds the others
        // shut; once it is done, the deck shuts as usual if the pointer has
        // left, and a deck under the pointer opens.
        readonly property bool replying: {
            for (let j = 0; j < rep.count; j++) {
                const it = rep.itemAt(j);
                if (it && it.replying)
                    return true;
            }
            return false;
        }
        onReplyingChanged: {
            if (replying) {
                win.heldBy = deck.app;
            } else if (win.heldBy === deck.app) {
                win.heldBy = "";
                if (deck.open && !over.hovered)
                    shut.restart();
            }
        }
        Connections {
            target: win
            function onHeldByChanged() {
                if (win.heldBy === "" && over.hovered)
                    deck.tryOpen();
            }
        }
        // A deck that becomes stacked under the pointer (its third card came
        // while the pointer was on it) opens at once.
        onStackedChanged: {
            if (!stacked) {
                if (deck.open)
                    win.openApp = "";
            } else if (over.hovered) {
                shut.stop();
                deck.tryOpen();
            }
        }

        Repeater {
            id: rep
            model: cardModel
            Toast {
                required property int card
                required property int index
                key: card
                tucked: deck.closed && index > 0
                more: index === 0 && deck.closed ? deck.n - 1 : 0
                z: -index
                width: deck.width - (deck.closed ? Math.min(index, 2) * 16 : 0)
                x: (deck.width - width) / 2
                height: tucked ? deck.frontHeight : implicitHeight
                hiddenUnder: (deck.closed && index > 2) || !deck.isShown(index)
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

        // An open deck taller than its room: the rest of its cards are in
        // the centre.
        Rectangle {
            visible: deck.overflows
            width: deck.width
            height: deck.lineHeight
            y: Ui.barOnTop ? deck.height - height : 0
            color: Theme.surface
            Label {
                anchors.centerIn: parent
                text: (rep.count - deck.shownCount) + " more from " + deck.app + " in Notifications"
                small: true
                color: Theme.subtext
            }
            MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: Ui.open("notifications")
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
        // Its reply field has the keys.
        readonly property bool replying: reply.input.activeFocus
        // Under another card, nothing in it is in reach, the keys included:
        // its reply, its buttons and its click (ADR 0335).
        enabled: !tucked && !hiddenUnder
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
