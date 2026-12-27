import QtQuick
import qs.services

// ADR 0346: one light at a time. Laid over a card, it takes no event and
// only tells Ui where the pointer is in the window; a real move hands the
// light back from the keys to the pointer. A row sliding under a still
// pointer moves nothing here, so it never steals the keys' light.
Item {
    // Every report of the pointer's place, for a view keeping its own keys.
    signal moved(point p)
    anchors.fill: parent
    z: 1000000
    HoverHandler {
        id: watch
        onPointChanged: if (hovered) {
            Ui.pointerMoved(watch.point.scenePosition);
            parent.moved(watch.point.scenePosition);
        }
    }
}
