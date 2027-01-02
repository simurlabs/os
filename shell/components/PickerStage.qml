import QtQuick
import qs.services
import "../services/CardsLogic.js" as Cards

// What the Themes room and the wallpaper room share (ADR 0404): the row
// of cards and the keys. Left and Right (H and L while nothing is typed)
// turn the row and try the chosen card on at once; Enter keeps it; Esc
// puts back what was in use. There is no search field: letters typed
// keep the cards whose names hold them, at once, and show centred above
// the row only while something is typed; Backspace takes the last one
// away, and Esc clears them before it closes anything. The pointer moved
// over a card chooses it, as the keys do (ADR 0419). A click chooses a
// card, a double click keeps it; where `keepOnClick` is set (the
// wallpaper changer), a click keeps it.
//
// The room says what to do with a card (tried, kept, put back); the stage
// only chooses. Items are the room's own; a card is known by its key
// (`keyOf`), so a list read again keeps the card that was chosen.
FocusScope {
    id: stage

    property var items: []
    property var keyOf: item => ""
    // The names a card is found by when letters are typed.
    property var words: item => []
    property alias pictureOf: row.pictureOf
    property alias paletteOf: row.paletteOf
    property alias nameOf: row.nameOf
    property alias keepOnClick: row.keepOnClick

    // The letters typed, and the cards they keep.
    property string typed: ""
    property var order: []
    readonly property alias at: row.at
    readonly property var chosen: row.chosen
    readonly property int chosenIndex: order[row.at] ?? -1

    // A card moved to, by key, pointer, click or letters: the room tries
    // it on.
    signal tried(int index)
    // Enter, or a double click on a card (a click with `keepOnClick`): the
    // room keeps it.
    signal kept(int index)
    // Esc with nothing typed: the room puts back what was in use and closes.
    signal putBack

    // The key of the item the room opened on (the one in use), kept
    // until the person moves: a list that arrives after the room opened
    // still opens on it (Greptile on #498).
    property string startKey: ""
    // The person moved along the row (keys, a click, letters typed).
    property bool moved: false
    // The stage being reset to open: nothing is tried meanwhile, so the
    // card chosen and what is worn never differ (Greptile on #498).
    property bool resetting: false

    // Where the item known by `key` is in the row now; -1 when it is not.
    function posOf(key) {
        if (key === "")
            return -1;
        for (let p = 0; p < stage.order.length; p++)
            if (stage.keyOf(stage.items[stage.order[p]]) === key)
                return p;
        return -1;
    }

    // The key of the item the room will open on next (the one in use).
    // While the stage is hidden the row rests there, nothing typed, so
    // what a closed room keeps decoded (ADR 0412) is what its next first
    // frame draws, even after the person moved or typed and left.
    property string restKey: ""

    // On the item known by `key`, nothing typed, nothing tried.
    function seat(key) {
        stage.resetting = true;
        stage.startKey = key;
        stage.moved = false;
        stage.typed = "";
        stage.order = Cards.filtered(stage.items, "", stage.words);
        row.setAt(Math.max(0, stage.posOf(key)));
        stage.resetting = false;
    }
    function rest() {
        if (!stage.visible && stage.restKey !== "")
            stage.seat(stage.restKey);
    }
    onVisibleChanged: rest()
    onRestKeyChanged: rest()

    // Opening, on the item known by `key` (the one in use), nothing
    // typed: nothing is tried until the person moves.
    function begin(key) {
        stage.seat(key);
        row.settle();
        row.drawNow();
        stage.forceActiveFocus();
    }

    function go(pos) {
        if (stage.order.length === 0)
            return;
        stage.moved = true;
        row.turnTo(pos);
        stage.tried(stage.order[row.at]);
    }

    // The letters typed changed: the best card they keep is chosen and
    // tried; with none typed again, the card chosen stays chosen.
    function refilter() {
        if (stage.resetting)
            return;
        if (stage.typed !== "")
            stage.moved = true;
        const was = stage.chosenIndex;
        stage.order = Cards.filtered(stage.items, stage.typed, stage.words);
        if (stage.order.length === 0) {
            row.setAt(0);
            return;
        }
        const keep = stage.typed === "" ? stage.order.indexOf(was) : -1;
        row.setAt(keep >= 0 ? keep : 0);
        if (stage.order[row.at] !== was)
            stage.tried(stage.order[row.at]);
    }
    onTypedChanged: refilter()

    // The list read again (a theme folder added or removed): the card
    // chosen stays chosen by its key; one that is gone gives its place
    // to the card now there, untried (the room ends the trying of a card
    // that went). Until the person moves, the card opened on is sought
    // first, so a list that comes late still opens on the one in use.
    property string chosenKey: ""
    onChosenChanged: stage.chosenKey = stage.chosen ? stage.keyOf(stage.chosen) : ""
    onItemsChanged: {
        const at = row.at;
        stage.order = Cards.filtered(stage.items, stage.typed, stage.words);
        let pos = stage.moved ? -1 : stage.posOf(stage.startKey);
        if (pos < 0)
            pos = stage.posOf(stage.chosenKey);
        row.setAt(pos >= 0 ? pos : Math.min(at, stage.order.length - 1));
    }

    Keys.onPressed: event => {
        Ui.key(event, true);
        const k = event.key;
        const held = event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier);
        const bare = stage.typed === "" && !held;
        if (k === Qt.Key_Escape) {
            if (stage.typed !== "")
                stage.typed = "";
            else
                stage.putBack();
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
            if (stage.order.length > 0)
                stage.kept(stage.order[row.at]);
        } else if (k === Qt.Key_Left || (k === Qt.Key_H && bare)) {
            stage.go(row.at - 1);
        } else if (k === Qt.Key_Right || (k === Qt.Key_L && bare)) {
            stage.go(row.at + 1);
        } else if (k === Qt.Key_Home) {
            stage.go(0);
        } else if (k === Qt.Key_End) {
            stage.go(stage.order.length - 1);
        } else if (k === Qt.Key_Backspace) {
            if (stage.typed === "")
                return;
            // Ctrl+Backspace takes them all; Backspace the last letter,
            // whole, whatever script it is in.
            stage.typed = held ? "" : Array.from(stage.typed).slice(0, -1).join("");
        } else if (!held && event.text !== "" && !/[\u0000-\u001f\u007f]/.test(event.text) && (stage.typed !== "" || event.text.trim() !== "")) {
            stage.typed += event.text;
        } else {
            return;
        }
        event.accepted = true;
    }

    // What was typed, above the row, only while something is.
    Label {
        objectName: "typed"
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(row.height / 2 - row.cardHeight / 2 - row.ringGap - row.ringWidth - height - Math.max(18, row.cardHeight * 0.05))
        width: Math.min(row.cardWidth, implicitWidth)
        horizontalAlignment: Text.AlignHCenter
        text: stage.typed
        visible: stage.typed !== ""
        font.pixelSize: Math.round(Math.max(18, row.cardHeight * 0.046) * Appearance.textScale)
        font.weight: Font.Medium
    }

    CardRow {
        id: row
        objectName: "cardRow"
        anchors.fill: parent
        items: stage.items
        order: stage.order
        readonly property var fit: Cards.cardSize(stage.width, stage.height)
        cardWidth: fit.w
        cardHeight: fit.h
        onPicked: pos => stage.go(pos)
        onKept: pos => {
            if (pos !== row.at)
                stage.go(pos);
            stage.kept(stage.order[row.at]);
        }
    }
}
