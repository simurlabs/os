import QtQuick
import qs.services

// How a bar cell answers (ADR 0256, 0367): one language for every cell,
// the launcher and the tray. It sits behind the cell's content, and it is
// only ever a fill: no line, no ring (Saman: nothing appears on a cell
// when its icon is clicked).
//  - under the pointer: a plain neutral fill, at once, and nothing else;
//  - its panel open, or a switch that is on: the same fill tinted with
//    the accent;
//  - chosen by the keys in bar mode: exactly the pointer's fill (ADR 0346);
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
    // The content that gives when pressed.
    property Item press: null

    // Read by tests/bar_cell_test.sh.
    readonly property alias plate: wash

    objectName: "cellFace"
    anchors.fill: parent
    z: -1

    readonly property bool lifted: hovered || open || focused || alert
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
        // A capsule (ADR 0347): its corner is Theme.radiusPill clamped to
        // half the cell's height; smoothed, since it no longer meets the
        // next cell's wash edge to edge.
        radius: Math.min(height / 2, Theme.radiusPill)
        antialiasing: true
        color: root.alert ? Theme.dangerSoft
             : root.open || root.held ? Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, Theme.dark ? 0.16 : 0.12)
             : Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06)
    }

    OpacityAnimator { id: fade; target: wash; to: 0; duration: Theme.motionFast; easing.type: Theme.curve; onFinished: root.held = false }
    ScaleAnimator { id: pressIn; target: root.press; to: 0.92; duration: 60; easing.type: Easing.OutQuad }
    ScaleAnimator { id: pressOut; target: root.press; to: 1; duration: Theme.motion; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
}
