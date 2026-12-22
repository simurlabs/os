import QtQuick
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

    implicitWidth: size
    implicitHeight: size
    // Smooth edges (ADR 0267): on the GPU the icon is drawn into its own
    // small layer with 4x multisampling, at the screen's pixels; the curve
    // renderer (ADR 0262) left some icons blank on a real Intel GPU. Under
    // a software scene graph QPainter already antialiases: no layer.
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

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
