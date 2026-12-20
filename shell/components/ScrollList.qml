import QtQuick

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
    implicitHeight: Math.min(col.implicitHeight, maxHeight)
    contentHeight: col.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    Column {
        id: col
        width: root.width
        spacing: 4
    }

    function reveal(item) {
        if (!item) return;
        const p = item.mapToItem(col, 0, 0);
        if (p.y < root.contentY + root.topInset) root.contentY = Math.max(0, p.y - root.topInset);
        else if (p.y + item.height > root.contentY + root.height) root.contentY = p.y + item.height - root.height;
    }
    Connections {
        target: root.Window.window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            for (let p = f; p; p = p.parent) if (p === col) { root.reveal(f); return; }
        }
    }
}
