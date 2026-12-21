import QtQuick
import Quickshell
import qs.services

// Simurvan's logo as Saman drew it (ADR 0257): the saffron Simurgh on its
// slate plate, art/simurgh.svg, a byte-for-byte copy of
// docs/assets/simurgh/simurgh.svg (licence: docs/assets/simurgh/LICENSE;
// never redrawn, recoloured or traced). It carries its own plate, so it
// reads the same on every theme, dark or light.
//
// Sharp at any scale: the vector is rasterised by Qt's SVG reader at the
// screen's own pixels. For a scalable image Qt multiplies `sourceSize`
// by the window's device pixel ratio (1.5 on a 150% screen) and draws it
// again when that ratio changes, so `sourceSize` is the size in logical
// pixels; multiplying it by the ratio here as well would draw it at twice
// the pixels and shrink it, softer and four times the memory. `pixels`
// is what it is drawn at, for tests/shell_about_test.sh. It is also set
// on whole screen pixels (`offset`): at 150% a logical pixel is one and a
// half, and an image placed between two would be smoothed across them.
Item {
    id: root
    property real size: 96
    // A calm, one-time arrival: a fade and a small grow on the render
    // thread; none with reduced motion.
    property bool reveal: true
    // The window's own ratio, which Qt draws the image at (1.5 at 150%);
    // the screen's (Screen.devicePixelRatio) is the whole number above it.
    readonly property real ratio: root.QsWindow.window && root.QsWindow.window.devicePixelRatio > 0 ? root.QsWindow.window.devicePixelRatio : 1
    readonly property int pixels: Math.round(root.size * root.ratio)
    // Where it sits in its window, at rest (a scale while arriving is not
    // a place), moved by under a screen pixel onto the grid. A binding: it
    // follows every parent that moves.
    readonly property point offset: {
        let x = 0, y = 0;
        for (let i = root; i; i = i.parent) {
            x += i.x;
            y += i.y;
        }
        const r = root.ratio;
        return Qt.point(Math.round(x * r) / r - x, Math.round(y * r) / r - y);
    }

    implicitWidth: size
    implicitHeight: size
    Accessible.role: Accessible.Graphic
    Accessible.name: "Simurvan"

    Image {
        id: logo
        x: root.offset.x
        y: root.offset.y
        width: root.size
        height: root.size
        source: "art/simurgh.svg"
        sourceSize: Qt.size(root.size, root.size)
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: false
        cache: true
        opacity: root.reveal && !Theme.reducedMotion ? 0 : 1
    }

    ParallelAnimation {
        id: arrive
        OpacityAnimator { target: logo; from: 0; to: 1; duration: Theme.motionSlow * 2; easing.type: Theme.curve }
        ScaleAnimator { target: logo; from: 0.94; to: 1; duration: Theme.motionSlow * 2; easing.type: Theme.curve }
    }
    Component.onCompleted: if (root.reveal && !Theme.reducedMotion) arrive.start()
}
