import QtQuick
import qs.services
import "../services/CardsLogic.js" as Cards

// One endless row of cards across the screen (ADR 0404): the Themes room's
// themes and the wallpaper room's pictures. The chosen card is about half
// the screen, whole and ringed in the accent; the others, smaller and
// dimmer the farther they are, go round it. Only the chosen card says its
// name, under it. Square, a hairline round each picture, and, when a card
// has colours, a thin strip of them along its bottom edge.
//
// Every card is made once for its item and only moved: a key turns the
// row, and each card slides, scales and fades to its new place by
// render-thread animators (x, scale, opacity), never by layout. The
// letters typed keep some cards and drop the rest (`order`): a card
// dropped fades where it is, and no picture is decoded again.
//
// The pointer chooses as the keys do (ADR 0419): moved over a card, that
// card is chosen, the one chosen card and its one ring shared by keys and
// pointer. Only the pointer's own moves count: a card sliding under a
// still pointer (the keys turned the row, letters were typed) or the row
// coming on the screen under it chooses nothing. Moves of less than a
// pixel add up, held against where the pointer was last counted (ADR
// 0419). While cards slide, where a card is drawn is not where it stands
// (the animators draw it on the render thread and set its place when they
// land), so the pointer moved then chooses nothing at once: once every
// card is in place, the card under where it went is chosen (ADR 0419).
Item {
    id: row

    // Every item, as the room has them; each gets one card.
    property var items: []
    // The cards shown, in order, as indexes into `items` (CardsLogic.filtered).
    property var order: []
    // The chosen card's position in `order`.
    property int at: 0
    // How far the row turned last (CardsLogic.step): the cards that went
    // with it slide; 0 when the order changed instead, and they are put
    // in place at once.
    property int turned: 0
    // What each item shows: its picture's path, its colours (none for no
    // strip) and its name.
    property var pictureOf: item => ""
    property var paletteOf: item => []
    property var nameOf: item => ""
    // The chosen card's size (CardsLogic.cardSize), and the gap between
    // cards as drawn.
    property int cardWidth: 880
    property int cardHeight: 550
    readonly property real gap: Math.round(cardWidth * 0.03)
    // The ring round the chosen card, outside it: its width and the room
    // between it and the picture.
    readonly property int ringWidth: 2
    readonly property int ringGap: 7
    // A click keeps a card (the wallpaper changer, ADR 0419); else a
    // click chooses it and a double click keeps it.
    property bool keepOnClick: false
    // Where the pointer was last seen over the row, in the row; null since
    // the row came on the screen (ADR 0419).
    property var pointer: null
    // How many slides and scalings are running now (ADR 0419).
    property int sliding: 0
    // The pointer moved while cards slid: choose under it once they land.
    property bool pending: false
    // Every card being put in place at once (settle()): a slide stopped
    // then is not yet a row in place.
    property bool settling: false

    signal picked(int pos)
    signal kept(int pos)
    // Every card put in its place at once (settle()).
    signal settled

    readonly property var where: Cards.positions(items.length, order)
    readonly property var chosen: order.length > 0 ? items[order[Math.max(0, Math.min(at, order.length - 1))]] : null

    // The pointer seen at `p`, in the row: when it moved (CardsLogic.moved),
    // the card under it is chosen, as a key would choose it.
    function pointed(p) {
        if (row.pointer === null) {
            row.pointer = Qt.point(p.x, p.y);
            return;
        }
        if (!Cards.moved(row.pointer, p))
            return;
        row.pointer = Qt.point(p.x, p.y);
        if (row.sliding > 0) {
            row.pending = true;
            return;
        }
        chooseAt(row.pointer);
    }
    // The card at `p` as it stands (every card in place) chosen, as a key
    // would choose it.
    function chooseAt(p) {
        row.pending = false;
        const card = row.childAt(p.x, p.y);
        if (card && card.shown === true && card.pos !== row.at)
            row.picked(card.pos);
    }
    // Every card in place after the pointer moved while they slid.
    function landed() {
        if (row.sliding === 0 && !row.settling && row.pending && row.pointer !== null && row.visible)
            chooseAt(row.pointer);
    }
    onSlidingChanged: landed()

    // Turn the row to `pos` (wrapped round), the short way.
    function turnTo(pos) {
        const n = row.order.length;
        if (n === 0)
            return;
        const to = ((pos % n) + n) % n;
        row.pending = false;
        row.turned = Cards.step(row.at, to, n);
        row.at = to;
    }
    // Put the row on `pos` at once: on opening, or when the order changed.
    function setAt(pos) {
        row.pending = false;
        row.turned = 0;
        row.at = Math.max(0, Math.min(pos, row.order.length - 1));
    }
    // Every card in its place at once, with nothing moving: when the row
    // comes on the screen.
    function settle() {
        row.turned = 0;
        row.settling = true;
        row.settled();
        row.settling = false;
        row.landed();
    }

    // Every card on the screen drawn with a picture, before the first
    // frame (Card.drawNow): as the row comes on the screen and as it opens.
    function drawNow() {
        for (let i = 0; i < cards.count; i++) {
            const c = cards.itemAt(i);
            if (c)
                c.drawNow();
        }
    }
    onVisibleChanged: {
        row.pointer = null;
        row.pending = false;
        if (visible) {
            drawNow();
            return;
        }
        for (let i = 0; i < cards.count; i++) {
            const c = cards.itemAt(i);
            if (c)
                c.whole();
        }
    }

    Repeater {
        id: cards
        model: row.items

        Item {
            id: card
            required property var modelData
            required property int index

            readonly property int pos: row.where[index] ?? -1
            readonly property bool shown: pos >= 0
            readonly property int d: Cards.distance(pos, row.at, row.order.length)
            readonly property bool isChosen: shown && d === 0
            // Drawn: kept and near enough to be on the screen; decoded a
            // card before that, so a card turning in is never empty.
            readonly property bool near: shown && Math.abs(d) <= Cards.farthest + 1
            // A card the letters drop keeps its picture while it is
            // dropped, when it was drawn then: it fades out whole and comes
            // back with no new decode (Greptile on #498), never a card that
            // was far when dropped. Read from `pos` alone, so the picture
            // never blinks out between two bindings. A closed room (ADR
            // 0410, 0412) keeps only what its first frame draws: the
            // chosen card's picture, and a small copy (`glimpse`) of each
            // other card on the screen; the rest decode again as it
            // opens, off the thread that draws, behind those copies.
            property bool holding: false
            function nearAt(p) {
                return p >= 0 && Math.abs(Cards.distance(p, row.at, row.order.length)) <= Cards.farthest + 1;
            }
            function hold() {
                if (card.pos >= 0)
                    card.holding = card.nearAt(card.pos);
            }
            onNearChanged: hold()
            // Closed, a card on the screen keeps the picture it has until
            // its small copy is ready, so a room opened again at once
            // never finds neither (Greptile on #506).
            readonly property bool keepsPicture: row.visible ? (pos >= 0 ? nearAt(pos) : holding) : pos >= 0 && (d === 0 || (wantsGlimpse && !glimpse.current && picture.status !== Image.Null))
            // A small copy while the room is closed, for each card on the
            // screen but the chosen one (one each side on a 16:9 screen):
            // at the size the nearest of them is drawn (Cards.scaleAt(1)),
            // so it is as sharp as the card drawn from it. Made while the
            // room is closed and left as it is while it is open, so
            // turning the row decodes no copy.
            readonly property bool wantsGlimpse: pos >= 0 && d !== 0 && Math.abs(d) <= Cards.farthest && Cards.onScreen(d, row.cardWidth, row.gap, row.width)
            readonly property real targetScale: Cards.scaleAt(d)
            // A picture's fade cut short by the row leaving the screen (an
            // animator on a hidden row is never drawn, so it never lands)
            // is put whole: a room opened again never shows a picture at
            // the start of a fade.
            function whole() {
                if (picture.status === Image.Ready && (show.running || picture.opacity !== 1)) {
                    show.stop();
                    picture.opacity = 1;
                }
            }
            // Opening with a card on the screen that has neither its
            // picture nor its copy ready (what is in use changed a moment
            // before): its copy is decoded now, before the first frame,
            // so no card is ever drawn bare. Only then does opening wait
            // on a picture.
            function drawNow() {
                card.whole();
                if (!card.shown || Math.abs(card.d) > Cards.farthest || !Cards.onScreen(card.d, row.cardWidth, row.gap, row.width))
                    return;
                if (picture.path === "" || picture.status === Image.Ready || glimpse.current)
                    return;
                glimpse.asynchronous = false;
                glimpse.source = "";
                glimpse.source = "file://" + picture.path;
                glimpse.asynchronous = true;
            }

            width: row.cardWidth
            height: row.cardHeight
            y: Math.round((row.height - height) / 2)
            z: 10 - Math.min(Math.abs(d), 9)
            transformOrigin: Item.Center
            opacity: 0
            scale: 1
            // A card dropped stays drawn until it has faded.
            visible: shown || fade.running

            Accessible.role: Accessible.RadioButton
            Accessible.name: row.nameOf(card.modelData) || ""
            Accessible.checked: card.isChosen

            // Where the card goes for its distance, and whether it slides
            // there (it went with the row) or is put there at once. Nothing
            // moves by an animator unless the row is on the screen and the
            // card was put in place there (settle): an animator started on
            // a hidden row is never drawn, and its card would keep its old
            // place.
            property int lastD: 0
            property bool placed: false
            function fadeTo(v, ms) {
                fade.stop();
                if (ms <= 0) {
                    card.opacity = v;
                    return;
                }
                fade.to = v;
                fade.duration = ms;
                fade.start();
            }
            function place() {
                const live = card.placed && row.visible && !Theme.reducedMotion;
                if (!card.shown) {
                    // Dropped by the letters typed: it fades where it is.
                    card.fadeTo(0, live ? Theme.motionFast : 0);
                    card.placed = false;
                    return;
                }
                const x = Math.round(row.width / 2 - width / 2 + Cards.offset(d, row.cardWidth, row.gap));
                const shade = Math.abs(d) <= Cards.farthest ? Cards.shadeAt(d) : 0;
                // Read from d itself: a binding on d may not have followed
                // it yet when this runs.
                const size = Cards.scaleAt(d);
                const slide = live && Cards.slides(card.lastD, d, row.turned);
                move.stop();
                grow.stop();
                if (slide) {
                    move.to = x;
                    move.start();
                    grow.to = size;
                    grow.start();
                    card.fadeTo(shade, Theme.motionSlow);
                } else {
                    card.x = x;
                    card.scale = size;
                    card.fadeTo(shade, live && card.opacity === 0 ? Theme.motionFast : 0);
                }
                card.lastD = d;
                card.placed = true;
            }
            onDChanged: place()
            onShownChanged: {
                hold();
                place();
            }
            Connections {
                target: row
                function onWidthChanged() {
                    card.placed = false;
                    card.place();
                }
                function onCardWidthChanged() {
                    card.placed = false;
                    card.place();
                }
                function onSettled() {
                    card.placed = false;
                    card.place();
                }
            }
            Component.onCompleted: place()

            XAnimator {
                id: move
                target: card
                duration: Theme.motionSlow
                easing.type: Theme.curve
                onRunningChanged: row.sliding += running ? 1 : -1
            }
            ScaleAnimator {
                id: grow
                target: card
                duration: Theme.motionSlow
                easing.type: Theme.curve
                onRunningChanged: row.sliding += running ? 1 : -1
            }
            OpacityAnimator {
                id: fade
                target: card
                easing.type: Theme.curve
            }

            // The ring round the chosen card, outside it, so the picture
            // stays whole.
            Rectangle {
                anchors.fill: face
                anchors.margins: -(row.ringGap + row.ringWidth)
                color: "transparent"
                border.color: Theme.accent
                border.width: row.ringWidth
                opacity: card.isChosen ? 1 : 0
                // An animator of no length never lands: reduced motion, or
                // a row not on the screen, sets it at once.
                Behavior on opacity {
                    enabled: !Theme.reducedMotion && row.visible
                    OpacityAnimator {
                        duration: Theme.motionFast
                    }
                }
            }

            Rectangle {
                id: face
                anchors.fill: parent
                readonly property var colours: row.paletteOf(card.modelData) || []
                color: colours.length > 0 ? colours[0] : Theme.surface
                clip: true

                Image {
                    id: glimpse
                    objectName: "glimpse"
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    mipmap: true
                    sourceSize.width: Math.round(row.cardWidth * Cards.scaleAt(1))
                    sourceSize.height: Math.round(row.cardHeight * Cards.scaleAt(1))
                    // Only ever this card's own picture as it is now, and
                    // only until the picture itself is drawn.
                    readonly property bool current: status === Image.Ready && picture.path !== "" && source.toString() === "file://" + picture.path
                    visible: current && picture.status !== Image.Ready
                }
                Binding {
                    target: glimpse
                    property: "source"
                    when: !row.visible
                    value: card.wantsGlimpse && picture.path !== "" ? "file://" + picture.path : ""
                    restoreMode: Binding.RestoreNone
                }

                Image {
                    id: picture
                    objectName: "picture"
                    anchors.fill: parent
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    // A large picture is decoded at the card's size and not
                    // kept in the engine's cache: each card holds its own.
                    cache: false
                    mipmap: true
                    sourceSize.width: row.cardWidth
                    sourceSize.height: row.cardHeight
                    readonly property string path: row.pictureOf(card.modelData) || ""
                    source: card.keepsPicture && path !== "" ? "file://" + path : ""
                    opacity: 0
                    visible: status === Image.Ready
                    onStatusChanged: {
                        if (status === Image.Ready) {
                            show.stop();
                            // Over its small copy it takes the copy's place
                            // at once: a fade would show the bare card.
                            if (Theme.reducedMotion || !row.visible || glimpse.current)
                                opacity = 1;
                            else
                                show.restart();
                        } else if (status !== Image.Loading) {
                            show.stop();
                            opacity = 0;
                        }
                    }
                    OpacityAnimator {
                        id: show
                        target: picture
                        from: 0
                        to: 1
                        duration: Theme.motionFast
                    }
                }

                // The colours, a thin strip along the bottom edge.
                Row {
                    objectName: "strip"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Math.max(3, Math.round(row.cardHeight * 0.0145))
                    visible: face.colours.length > 0
                    Repeater {
                        model: face.colours
                        Rectangle {
                            required property var modelData
                            required property int index
                            // Whole pixels, the last one taking what is left.
                            readonly property int each: Math.floor(face.width / face.colours.length)
                            width: index === face.colours.length - 1 ? face.width - each * index : each
                            height: parent.height
                            color: modelData
                        }
                    }
                }

                // The hairline, over the picture, a pixel on the screen
                // at every size the card is drawn.
                Rectangle {
                    anchors.fill: parent
                    color: "transparent"
                    border.color: Qt.alpha(Theme.text, 0.16)
                    border.width: 1 / Math.max(0.2, card.targetScale)
                }
            }

            MouseArea {
                anchors.fill: parent
                enabled: card.shown
                cursorShape: Qt.PointingHandCursor
                onClicked: row.keepOnClick ? row.kept(card.pos) : row.picked(card.pos)
                onDoubleClicked: {
                    if (!row.keepOnClick)
                        row.kept(card.pos);
                }
            }
        }
    }

    // Where the pointer is over the row, cards and the room around them
    // alike, taking nothing from the cards' clicks (ADR 0348).
    HoverHandler {
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onPointChanged: {
            if (hovered)
                row.pointed(point.position);
        }
    }

    // The chosen card's name, under it; nothing else is said.
    Label {
        id: name
        objectName: "cardName"
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(row.height / 2 + row.cardHeight / 2 + row.ringGap + row.ringWidth + Math.max(18, row.cardHeight * 0.05))
        width: Math.min(row.cardWidth, implicitWidth)
        horizontalAlignment: Text.AlignHCenter
        text: row.chosen ? row.nameOf(row.chosen) || "" : ""
        visible: text !== ""
        font.pixelSize: Math.round(Math.max(18, row.cardHeight * 0.042) * Appearance.textScale)
        font.weight: Font.Medium
    }
}
