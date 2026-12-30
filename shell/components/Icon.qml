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
    // ADR 0377: a shade under the strokes (transparent: none).
    property color shade: "transparent"
    readonly property color shadeFaint: Qt.rgba(shade.r, shade.g, shade.b, shade.a * 0.5)
    property real size: 20
    // The stroke on the 24-unit grid; the menu draws a little bolder
    // (ADR 0217).
    property real weight: 1.75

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
    // In a bar with no strip (ADR 0377): the same shape again one pixel
    // lower in `shade`, under the strokes, so it reads on any wallpaper.
    // Made only when asked for; no layer or effect of its own (ADR 0256).
    Loader {
        active: root.shade.a > 0
        z: -1
        y: 1
        width: root.width
        height: root.height
        sourceComponent: Component {
            Shape {
                width: 24
                height: 24
                scale: root.size / 24
                transformOrigin: Item.TopLeft
                // The geometry renderer, the one that drew everywhere (ADR 0267).
                preferredRendererType: Shape.GeometryRenderer
                ShapePath {
                    strokeColor: root.shade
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
    }
}
