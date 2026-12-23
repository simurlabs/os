import QtQuick
import QtQuick.Window
import QtQuick.Shapes
import "SimurghMark.js" as Mark

// The Simurgh, Simurvan's logo, in one colour (ADR 0239): the bar's menu
// button. The bird's path (SimurghMark.js, generated from the logo by
// packaging/simurgh/mark.py) is filled in `color`, so it takes the
// theme's. A Shape like Icon.qml, never an image recoloured by a shader
// effect: the shell may run on a software scene graph (ADR 0036), where
// no effect draws.
Item {
    id: root
    property color color: "transparent"
    property real size: 22

    implicitWidth: Math.round(size * dpr) / dpr
    implicitHeight: Math.round(size * dpr) / dpr
    // Smooth edges (ADR 0267): on the GPU the icon is drawn into its own
    // small layer with 4x multisampling, at the screen's pixels; the curve
    // renderer (ADR 0262) left some icons blank on a real Intel GPU. Under
    // a software scene graph QPainter already antialiases: no layer.
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    // ADR 0281: one texel for each pixel of the screen, read as it is (a
    // smoothed layer went soft at a fractional scale such as 1.25).
    // The window's own ratio (1.25), not the screen's whole number above
    // it (Screen.devicePixelRatio can say 2 for a window drawn at 1.25).
    Loader {
        id: windowRatio
        source: "WindowRatio.qml"
    }
    readonly property real dpr: windowRatio.item && windowRatio.item.ratio > 0 ? windowRatio.item.ratio : (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1)
    // Shown at its own size, the layer is read texel for texel; scaled by
    // a parent (a press, the bar's shrink) it is smoothed, so no row or
    // column is skipped while it moves.
    readonly property real sceneScale: {
        let s = root.scale;
        for (let p = root.parent; p; p = p.parent)
            s *= p.scale;
        return s;
    }
    layer.textureSize: Qt.size(Math.round(width * dpr), Math.round(height * dpr))
    layer.smooth: Math.abs(root.sceneScale - 1) > 0.001

    Shape {
        width: 100
        height: 100
        scale: root.size / 100
        transformOrigin: Item.TopLeft
        // The geometry renderer, the one that drew everywhere (ADR 0267).
        preferredRendererType: Shape.GeometryRenderer
        ShapePath {
            strokeWidth: -1
            fillColor: root.color
            fillRule: ShapePath.OddEvenFill
            PathSvg { path: Mark.path }
        }
    }
}
