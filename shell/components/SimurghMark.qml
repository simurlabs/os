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
    // ADR 0377: a shade under it (transparent: none).
    property color shade: "transparent"
    readonly property color shadeFaint: Qt.rgba(shade.r, shade.g, shade.b, shade.a * 0.5)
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
    // In a bar with no strip (ADR 0377): the same shape again one pixel
    // lower in `shade`, under it, so it reads on any wallpaper. Made only
    // when asked for; no layer or effect of its own (ADR 0256).
    Loader {
        active: root.shade.a > 0
        z: -1
        y: 1
        width: root.width
        height: root.height
        sourceComponent: Component {
            Shape {
                width: 100
                height: 100
                scale: root.size / 100
                transformOrigin: Item.TopLeft
                // The geometry renderer, the one that drew everywhere (ADR 0267).
                preferredRendererType: Shape.GeometryRenderer
                ShapePath {
                    strokeWidth: -1
                    fillColor: root.shade
                    fillRule: ShapePath.OddEvenFill
                    PathSvg { path: Mark.path }
                }
            }
        }
    }
}
