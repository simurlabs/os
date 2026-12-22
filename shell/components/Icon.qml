import QtQuick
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

    implicitWidth: size
    implicitHeight: size

    Shape {
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        // Smooth edges (ADR 0262): the curve renderer antialiases at the
        // screen's own pixels, at any scale. Under a software scene graph
        // (ADR 0036) it drew nothing until a colour changed (ADR 0187), so
        // there the default renderer draws, with hard edges.
        preferredRendererType: GraphicsInfo.api === GraphicsInfo.Software ? Shape.GeometryRenderer : Shape.CurveRenderer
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
