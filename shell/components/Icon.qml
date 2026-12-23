import QtQuick
import QtQuick.Window
import QtQuick.Shapes
import "Icons.js" as Icons

// One line icon. `name` is a key of Icons.js; `color` follows the
// surrounding text unless set. Drawn on a 24-unit grid and scaled, so the
// stroke stays 1.75 units at every size.
Item {
    id: root
    property string name: ""
    property color color: "transparent"
    property real size: 20
    // The stroke on the 24-unit grid; the menu draws a little bolder
    // (ADR 0217).
    property real weight: 1.75

    // Whole screen pixels at any scale (ADR 0281).
    implicitWidth: Math.round(size * dpr) / dpr
    implicitHeight: Math.round(size * dpr) / dpr
    // Smooth edges (ADR 0267): on the GPU the icon is drawn into its own
    // small layer with 4x multisampling, at the screen's pixels; the curve
    // renderer (ADR 0262) left some icons blank on a real Intel GPU. Under
    // a software scene graph QPainter already antialiases: no layer.
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    // ADR 0281: one texel for each pixel of the screen, read as it is. At a
    // fractional scale (1.25) a smoothed layer was resampled across pixel
    // edges and the icon came out soft; the size is snapped to whole
    // screen pixels and the texture read without smoothing.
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
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        // The geometry renderer, the one that drew everywhere (ADR 0267).
        preferredRendererType: Shape.GeometryRenderer
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.weight
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg {
                path: Icons.path(root.name)
            }
        }
    }
}
