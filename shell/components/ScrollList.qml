import QtQuick
import qs.services

// A column that scrolls to keep the focused row in view. Keyboard users
// never lose the focus off-screen.
Flickable {
    id: root
    default property alias content: col.data
    property real maxHeight: 300
    property alias spacing: col.spacing
    // Rows the page pins over the column's top (Appearance's live picture);
    // a focused row is revealed below them, never behind them.
    property real topInset: 0
    // ADR 0297: room each side for a row's hover edge, which stands 8 px
    // out from its content; the page pulls the list out by as much.
    property real bleed: 0
    // ADR 0299: one glass for the list that glides to the row under the
    // pointer; rows hand it their hover (Feel). Off, each row wears its own.
    property bool glide: true
    property Item glideTarget: null
    function glideTo(feel) {
        glidePlace(feel);
        leaving.stop();
        glideTarget = feel;
    }
    // Where the glass sits over a row; a refresh only moves it, so a row
    // the pointer just left is still let go when the wait runs out.
    function glidePlace(feel) {
        const p = feel.mapToItem(col, 0, 0);
        glass.at = Qt.rect(col.x + p.x, col.y + p.y, feel.width, feel.height);
    }
    function glideRefresh() {
        if (glideTarget)
            Qt.callLater(() => glideTarget && glidePlace(glideTarget));
    }
    // A row the pointer left: the glass waits a moment for the next row,
    // so moving across the gap between rows glides rather than blinks.
    function glideAway(feel) {
        if (glideTarget === feel)
            leaving.restart();
    }
    Timer {
        id: leaving
        interval: 70
        onTriggered: root.glideTarget = null
    }
    implicitHeight: Math.min(col.implicitHeight, maxHeight)
    contentHeight: col.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    GlideGlass {
        id: glass
        visible: root.glide
        target: root.glideTarget
    }
    Column {
        id: col
        x: root.bleed
        width: root.width - 2 * root.bleed
        spacing: 4
        // Rows that come or go under the glass: it follows its row.
        onImplicitHeightChanged: root.glideRefresh()
        onWidthChanged: root.glideRefresh()
    }
    // The row it stands on changes size (the launcher resized, a row
    // grew): the glass takes the row's new bounds, not the old ones.
    Connections {
        target: root.glideTarget
        ignoreUnknownSignals: true
        function onWidthChanged() {
            root.glideRefresh();
        }
        function onHeightChanged() {
            root.glideRefresh();
        }
    }

    function reveal(item) {
        if (!item)
            return;
        const p = item.mapToItem(col, 0, 0);
        if (p.y < root.contentY + root.topInset)
            root.contentY = Math.max(0, p.y - root.topInset);
        else if (p.y + item.height > root.contentY + root.height)
            root.contentY = p.y + item.height - root.height;
    }
    Connections {
        target: root.Window.window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            for (let p = f; p; p = p.parent)
                if (p === col) {
                    root.reveal(f);
                    return;
                }
        }
    }
}
