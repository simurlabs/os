import QtQuick
import qs.services

// ADR 0346, 0348: one light at a time. A HoverHandler on the card it is
// declared in (the menu, a panel, the Shelf), never an item laid over it:
// an item stacked on top takes the hover and Qt delivers it no further,
// so no row under it would ever light (ADR 0348). On the card itself it
// sees every move over the card's children and takes nothing from them;
// it only tells Ui where the pointer is in the window, and a real move
// hands the light back from the keys to the pointer. A row sliding under
// a still pointer moves nothing here, so it never steals the keys' light.
HoverHandler {
    id: watch
    // Every report of the pointer's place, for a view keeping its own keys.
    signal moved(point p)
    onPointChanged: if (watch.hovered) {
        Ui.pointerMoved(watch.point.scenePosition);
        watch.moved(watch.point.scenePosition);
    }
}
