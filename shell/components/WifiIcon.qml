import QtQuick
import QtQuick.Shapes
import "Icons.js" as Icons

// Wi-Fi with its arcs lit by signal: `level` 0..3. Unlit arcs stay faint so
// the shape is always recognizable. Off or disconnected shows wifi-off.
Item {
    id: root
    property int level: 3
    property bool off: false
    property color color: "transparent"
    property real size: 20

    implicitWidth: size
    implicitHeight: size

    Icon {
        visible: root.off
        name: "wifi-off"
        color: root.color
        size: root.size
    }

    Shape {
        visible: !root.off
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft

        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.75
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathSvg { path: Icons.WIFI_DOT }
        }
        ShapePath {
            strokeColor: Qt.rgba(root.color.r, root.color.g, root.color.b, root.level >= 1 ? 1 : 0.28)
            strokeWidth: 1.75
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathSvg { path: Icons.WIFI_ARCS[0] }
        }
        ShapePath {
            strokeColor: Qt.rgba(root.color.r, root.color.g, root.color.b, root.level >= 2 ? 1 : 0.28)
            strokeWidth: 1.75
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathSvg { path: Icons.WIFI_ARCS[1] }
        }
        ShapePath {
            strokeColor: Qt.rgba(root.color.r, root.color.g, root.color.b, root.level >= 3 ? 1 : 0.28)
            strokeWidth: 1.75
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathSvg { path: Icons.WIFI_ARCS[2] }
        }
    }
}
