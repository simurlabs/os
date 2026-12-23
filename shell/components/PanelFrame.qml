import QtQuick

// The panel card's page holder (ADR 0274): it scrolls only when the page
// is longer than the card, and keeps the row that takes the keyboard in
// view, with a margin, by the least movement. Plain Qt Quick, so a test
// drives it without the shell.
Flickable {
    id: root
    // The margin kept above or under a revealed row.
    property real margin: 8

    contentWidth: width
    interactive: contentHeight > height + 1
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick

    // Whether `item` is drawn inside this frame's content.
    function holds(item) {
        for (let p = item; p; p = p.parent)
            if (p === root.contentItem)
                return true;
        return false;
    }
    // Scroll the least that shows all of `item`; nothing when it is
    // already shown, when the page fits, or when it is not on the page.
    function reveal(item) {
        if (!item || !interactive || !holds(item))
            return;
        const r = item.mapToItem(root.contentItem, 0, 0, item.width, item.height);
        const most = Math.max(0, contentHeight - height);
        if (r.y < contentY)
            contentY = Math.max(0, r.y - margin);
        else if (r.y + r.height > contentY + height)
            contentY = Math.min(most, r.y + r.height - height + margin);
    }
    // A new page starts at its top.
    function reset() {
        contentY = 0;
    }
}
