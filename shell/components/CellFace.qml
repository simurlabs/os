import QtQuick
import qs.services

// How a bar cell answers (ADR 0256): one language for every cell, the
// launcher and the tray. It sits behind the cell's content:
//  - under the pointer: a plain neutral fill, at once, and nothing else;
//  - its panel open: the same fill tinted with the accent, and a 2 px
//    accent line across the whole cell on the side the panel stands
//    (only the cell wears it; the panel has none), grown from the middle;
//  - a switch that is on: the tinted fill, no line;
//  - chosen by the keys in bar mode: the neutral fill and a square ring;
//  - warning: the danger fill, always;
//  - pressed: the content gives a little (`press` is the content's item).
// Arriving is instant; leaving fades in Theme.motionFast. Every move is a
// render-thread animator started from a change handler: nothing here is a
// binding on a value that moves, no layer, no shader, no size ever changes,
// so a hover redraws one rectangle and re-lays out nothing. Under a
// software scene graph the same animators run on the main thread and
// touch only these rectangles' opacity and scale.
Item {
    id: root
    property bool hovered: false
    property bool pressed: false
    property bool open: false
    property bool focused: false
    property bool alert: false
    // The cell opens a panel (or a menu): open, it wears the line.
    property bool threaded: false
    // The content that gives when pressed.
    property Item press: null

    // Read by tests/bar_cell_test.sh.
    readonly property alias plate: wash
    readonly property alias ring: ringRect
    readonly property alias thread: threadLine

    objectName: "cellFace"
    anchors.fill: parent
    z: -1

    readonly property bool lifted: hovered || open || focused || alert
    readonly property bool lined: open && threaded
    // The tint stays while an open cell fades out, so it never turns grey
    // on its way out.
    property bool held: false

    onLiftedChanged: {
        if (lifted) held = false;
        show();
    }
    onOpenChanged: {
        // Read the inputs, not `lifted`: its own update may come after this.
        if (!open) held = !(hovered || focused || alert) && !Theme.reducedMotion;
    }
    onLinedChanged: {
        grow.stop();
        lineOut.stop();
        if (Theme.reducedMotion || !visible) {
            threadLine.scale = 1;
            threadLine.opacity = lined ? 1 : 0;
        } else if (lined) {
            // From the middle outwards.
            threadLine.scale = 0.3;
            threadLine.opacity = 1;
            grow.restart();
        } else {
            threadLine.scale = 1;
            lineOut.restart();
        }
    }
    onPressedChanged: {
        if (!press) return;
        pressIn.stop();
        pressOut.stop();
        if (Theme.reducedMotion) press.scale = pressed ? 0.92 : 1;
        else if (pressed) pressIn.restart();
        else pressOut.restart();
    }
    // Hidden, re-shown or made again: no fade is left half way, the fill
    // is what the state says at once (an animator on a hidden item may
    // never run to its end).
    onVisibleChanged: settle()
    Component.onCompleted: settle()

    // In at once; out in motionFast.
    function show() {
        fade.stop();
        if (lifted || Theme.reducedMotion || !visible) wash.opacity = lifted ? 1 : 0;
        else fade.restart();
    }
    function settle() {
        fade.stop();
        grow.stop();
        lineOut.stop();
        threadLine.scale = 1;
        threadLine.opacity = lined ? 1 : 0;
        pressIn.stop();
        pressOut.stop();
        held = false;
        wash.opacity = lifted ? 1 : 0;
        if (press) press.scale = 1;
    }

    Rectangle {
        id: wash
        anchors.fill: parent
        opacity: 0
        // A capsule, as COSMIC's applet button (ADR 0347): its corner is
        // radius_xl clamped to half the cell's height; smoothed, since it
        // no longer meets the next cell's wash edge to edge.
        radius: Math.min(height / 2, Theme.radiusApplet)
        antialiasing: true
        color: root.alert ? Theme.dangerSoft
             : root.open || root.held ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.dark ? 0.16 : 0.12)
             : Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06)
    }
    Rectangle {
        id: threadLine
        // On the bar's edge toward the desktop, wherever the bar sits
        // (ADR 0282): its length along the bar.
        x: Ui.barEdge === "left" ? root.width - width : 0
        y: Ui.barEdge === "top" ? root.height - height : 0
        width: Ui.barVertical ? 2 : root.width
        height: Ui.barVertical ? root.height : 2
        opacity: 0
        antialiasing: false
        color: Theme.accent
    }
    // Bar mode's choice: square, like the bar (ADR 0185, 0246).
    Rectangle {
        id: ringRect
        anchors.fill: parent
        anchors.margins: 3
        visible: root.focused
        antialiasing: false
        color: "transparent"
        border.color: Theme.accent
        border.width: 2
    }

    OpacityAnimator { id: fade; target: wash; to: 0; duration: Theme.motionFast; easing.type: Theme.curve; onFinished: root.held = false }
    ScaleAnimator { id: grow; target: threadLine; to: 1; duration: Theme.motion; easing.type: Theme.curve }
    OpacityAnimator { id: lineOut; target: threadLine; to: 0; duration: Theme.motionFast; easing.type: Theme.curve }
    ScaleAnimator { id: pressIn; target: root.press; to: 0.92; duration: 60; easing.type: Easing.OutQuad }
    ScaleAnimator { id: pressOut; target: root.press; to: 1; duration: Theme.motion; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
}
