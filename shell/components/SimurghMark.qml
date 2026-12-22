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

    Shape {
        width: 100
        height: 100
        scale: root.size / 100
        transformOrigin: Item.TopLeft
        // Smooth edges (ADR 0262): the curve renderer antialiases at the
        // screen's own pixels, at any scale. Under a software scene graph
        // (ADR 0036) it drew nothing until a colour changed (ADR 0187), so
        // there the default renderer draws, with hard edges.
        preferredRendererType: GraphicsInfo.api === GraphicsInfo.Software ? Shape.GeometryRenderer : Shape.CurveRenderer
        ShapePath {
            strokeWidth: -1
            fillColor: root.color
            fillRule: ShapePath.OddEvenFill
            PathSvg { path: Mark.path }
        }
    }
}
