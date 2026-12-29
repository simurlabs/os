import QtQuick

// Work put off to just after this frame that dies with its owner (ADR
// 0367). Qt.callLater keeps a page's function after the page is gone and
// runs it then ("TypeError: Property 'refind' of object ... is not a
// function"); a Soon is the page's own child, so it stops with the page.
// Like Qt.callLater, the same function asked for twice runs once.
Timer {
    id: root
    property var queue: []
    interval: 0
    repeat: false
    function call(fn) {
        if (root.queue.indexOf(fn) < 0)
            root.queue.push(fn);
        root.restart();
    }
    onTriggered: {
        const q = root.queue;
        root.queue = [];
        for (const fn of q)
            fn();
    }
}
