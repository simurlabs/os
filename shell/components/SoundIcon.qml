import QtQuick
import QtQuick.Window
import QtQuick.Shapes

// Sound (ADR 0269), as the Wi-Fi fan (ADR 0268): a filled speaker and
// three waves, faint, lit one by one as the volume rises (`volume` 0..1:
// none at 0, one to a third, two to two thirds, three above). Muted: the
// same speaker, its outline alone, no waves, and a cross in front of it.
// Smooth as every icon (ADR 0267).
Item {
    id: root
    property real volume: 0.6
    property bool muted: false
    property color color: "transparent"
    property real size: 20

    implicitWidth: Math.round(size * dpr) / dpr
    implicitHeight: Math.round(size * dpr) / dpr
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    // ADR 0281: one texel for each pixel of the screen, read as it is (a
    // smoothed layer went soft at a fractional scale such as 1.25).
    readonly property real dpr: Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1
    layer.textureSize: Qt.size(Math.round(width * dpr), Math.round(height * dpr))
    layer.smooth: false

    // How many waves the volume lights.
    readonly property int waves: muted || volume <= 0 ? 0 : volume < 0.34 ? 1 : volume < 0.67 ? 2 : 3
    readonly property color faint: Qt.rgba(color.r, color.g, color.b, 0.28)
    // A wave of radius r around the speaker's mouth, on the 24-unit grid.
    function wave(r) {
        const x = (11 + r * 0.766).toFixed(2), dy = r * 0.643;
        return "M" + x + " " + (12 - dy).toFixed(2) + "A" + r + " " + r + " 0 0 1 " + x + " " + (12 + dy).toFixed(2);
    }

    Shape {
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.GeometryRenderer
        // The speaker: filled, or, muted, its outline alone.
        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.5
            joinStyle: ShapePath.RoundJoin
            fillColor: root.muted ? "transparent" : root.color
            PathSvg { path: "M3 9.5H6.5L11 5.2V18.8L6.5 14.5H3Z" }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 1 ? root.color : root.faint
            strokeWidth: 1.75
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(4) }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 2 ? root.color : root.faint
            strokeWidth: 1.75
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(7.5) }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 3 ? root.color : root.faint
            strokeWidth: 1.75
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(11) }
        }
        // Muted: a cross in front of it, where the waves were.
        ShapePath {
            strokeColor: root.muted ? root.color : "transparent"
            strokeWidth: 1.75
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M15 9L21 15M21 9L15 15" }
        }
    }
}
