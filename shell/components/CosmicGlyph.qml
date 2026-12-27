import QtQuick
import QtQuick.Shapes
import "icons/CosmicIcons.js" as Cosmic

// One symbolic status icon from Cosmic Icons (System76, CC-BY-SA-4.0;
// ADR 0347), drawn from its 16 px path data filled in `color`, at `size`
// (16 on the bar at scale 1, as a symbolic applet icon at panel size XS).
// Parts the source draws at 35 % stay at 35 % of the ink.
Item {
    id: root
    property string name: ""
    property color color: "transparent"
    property real size: 16
    readonly property var parts: Cosmic.of(name)

    implicitWidth: size
    implicitHeight: size
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

    Repeater {
        model: root.parts
        Shape {
            required property var modelData
            width: 16
            height: 16
            scale: root.size / 16
            transformOrigin: Item.TopLeft
            x: (modelData.x || 0) * root.size / 16
            opacity: modelData.o
            preferredRendererType: Shape.GeometryRenderer
            ShapePath {
                strokeColor: "transparent"
                fillColor: root.color
                fillRule: modelData.e ? ShapePath.OddEvenFill : ShapePath.WindingFill
                PathSvg { path: modelData.d }
            }
        }
    }
}
