import QtQuick
import qs.services

// How a bar cell answers (ADR 0256): one language for every cell, the
// launcher and the tray. It sits behind the cell's content and draws:
//  - under the pointer: a quiet wash at once, and on a cell that opens a
//    panel a short accent tick on the side the panel comes from;
//  - pressed: the content gives a little (`press` is the content's item);
//  - its panel open: the wash turns to the accent and the tick stretches
//    into a thread across the whole cell, the same thread the panel's
//    card wears on its edge right above it (Panel.qml), so the two read
//    as one piece;
//  - chosen by the keys in bar mode: the wash and a square accent ring;
//  - warning: the danger wash, always.
// Arriving is instant; leaving fades in Theme.motionFast. Every move is a
// render-thread animator started from a change handler: nothing here is a
// binding on a value that moves, no layer, no shader, no size ever changes,
// so a hover redraws three rectangles and re-lays out nothing. Under a
// software scene graph the same animators run on the main thread and
// touch only these rectangles' opacity and scale.
Item {
    id: root
    property bool hovered: false
    property bool pressed: false
    property bool open: false
    property bool focused: false
    property bool alert: false
    // The cell opens a panel: the tick says where it comes from.
    property bool points: false
    // The content that gives when pressed.
    property Item press: null

    // Read by tests/bar_cell_test.sh.
    readonly property alias plate: wash
    readonly property alias tick: tickLine
    readonly property alias thread: threadLine
    readonly property alias ring: ringRect

    objectName: "cellFace"
    anchors.fill: parent
    z: -1

    readonly property bool lifted: hovered || open || focused || alert
    readonly property bool ticked: hovered && points && !open
    readonly property real edgeY: Ui.barOnTop ? height - 2 : 0

    // The accent wash stays while an open cell fades out, so it never
    // flicks grey on its way out.
    property bool held: false
    onLiftedChanged: {
        if (lifted) held = false;
        show(wash, plateOut, lifted);
    }
    onTickedChanged: show(tickLine, tickOut, ticked)
    onOpenChanged: {
        if (!open) {
            held = !lifted && !Theme.reducedMotion;
            threadIn.stop();
            threadLine.scale = 1;
            show(threadLine, threadOut, false);
            return;
        }
        threadOut.stop();
        if (Theme.reducedMotion) {
            threadLine.scale = 1;
            threadLine.opacity = 1;
            return;
        }
        // The thread grows out of the tick, from the middle outwards.
        threadIn.from = width > 0 ? Math.min(1, tickLine.width / width) : 0.3;
        threadLine.scale = threadIn.from;
        threadLine.opacity = 1;
        threadIn.restart();
    }
    onPressedChanged: {
        if (!press) return;
        pressIn.stop();
        pressOut.stop();
        if (Theme.reducedMotion) press.scale = pressed ? 0.92 : 1;
        else if (pressed) pressIn.restart();
        else pressOut.restart();
    }
    Component.onCompleted: {
        wash.opacity = lifted ? 1 : 0;
        tickLine.opacity = ticked ? 1 : 0;
        threadLine.opacity = open ? 1 : 0;
    }

    // In at once; out in motionFast.
    function show(item, out, on) {
        out.stop();
        if (on || Theme.reducedMotion) item.opacity = on ? 1 : 0;
        else out.restart();
    }

    Rectangle {
        id: wash
        anchors.fill: parent
        opacity: 0
        color: root.alert ? Theme.dangerSoft
             : root.open || root.held ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.dark ? 0.16 : 0.12)
             : Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06)
    }
    Rectangle {
        id: tickLine
        anchors.horizontalCenter: parent.horizontalCenter
        y: root.edgeY
        width: 12
        height: 2
        opacity: 0
        color: Theme.accent
    }
    Rectangle {
        id: threadLine
        x: 0
        y: root.edgeY
        width: root.width
        height: 2
        opacity: 0
        color: Theme.accent
    }
    // Bar mode's choice: square, like the bar (ADR 0185, 0246).
    Rectangle {
        id: ringRect
        anchors.fill: parent
        anchors.margins: 3
        visible: root.focused
        color: "transparent"
        border.color: Theme.accent
        border.width: 2
    }

    OpacityAnimator { id: plateOut; target: wash; to: 0; duration: Theme.motionFast; easing.type: Theme.curve; onFinished: root.held = false }
    OpacityAnimator { id: tickOut; target: tickLine; to: 0; duration: Theme.motionFast; easing.type: Theme.curve }
    OpacityAnimator { id: threadOut; target: threadLine; to: 0; duration: Theme.motionFast; easing.type: Theme.curve }
    ScaleAnimator { id: threadIn; target: threadLine; to: 1; duration: Theme.motion; easing.type: Theme.curve }
    ScaleAnimator { id: pressIn; target: root.press; to: 0.92; duration: 60; easing.type: Easing.OutQuad }
    ScaleAnimator { id: pressOut; target: root.press; to: 1; duration: Theme.motion; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
}
