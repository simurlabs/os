import QtQuick
import QtQuick.Shapes

// A soft light: a disc of `tint` fading to nothing, drifting slowly on a
// small loop around (cx, cy). Drawn once; only its position animates.
Item {
    id: root
    property color tint: "white"
    property real size: 800
    property real cx: 0
    property real cy: 0
    property real drift: 60
    property int period: 30000
    property real phase: 0       // 0..1, where on the loop it starts
    property real strength: 0.30

    property real t: phase * Math.PI * 2
    width: size
    height: size
    x: cx - size / 2 + Math.cos(t) * drift
    y: cy - size / 2 + Math.sin(t * 2) * drift * 0.5

    NumberAnimation on t {
        running: root.period > 0 && root.visible
        from: root.phase * Math.PI * 2
        to: root.phase * Math.PI * 2 + Math.PI * 2
        duration: root.period
        loops: Animation.Infinite
    }

    Shape {
        anchors.fill: parent
        ShapePath {
            strokeWidth: -1
            fillGradient: RadialGradient {
                centerX: root.size / 2
                centerY: root.size / 2
                centerRadius: root.size / 2
                focalX: centerX
                focalY: centerY
                GradientStop { position: 0.0; color: Qt.rgba(root.tint.r, root.tint.g, root.tint.b, root.strength) }
                GradientStop { position: 0.45; color: Qt.rgba(root.tint.r, root.tint.g, root.tint.b, root.strength * 0.35) }
                GradientStop { position: 1.0; color: Qt.rgba(root.tint.r, root.tint.g, root.tint.b, 0) }
            }
            PathAngleArc {
                centerX: root.size / 2
                centerY: root.size / 2
                radiusX: root.size / 2
                radiusY: root.size / 2
                startAngle: 0
                sweepAngle: 360
            }
        }
    }
}
