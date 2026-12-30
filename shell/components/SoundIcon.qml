import QtQuick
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
    // ADR 0377: a shade under the strokes (transparent: none).
    property color shade: "transparent"
    readonly property color shadeFaint: Qt.rgba(shade.r, shade.g, shade.b, shade.a * 0.5)
    property real size: 20
    // In the bar (ADR 0284): drawn as large as fits one box, stroke
    // included: as wide as a line icon (2 to 22 on the 24 grid with its
    // stroke: 21.75) and as tall as the fitted speaker (16.75), the
    // status icons' row. Wide glyphs fill its width, a tall one (the
    // Bluetooth rune) its height, so none stands taller than the row.
    // Centred in a square of `size`; the strokes keep their width on
    // screen. Elsewhere it is drawn as it is.
    property bool fit: false
    // Its ink on its grid, stroke included.
    readonly property rect ink: Qt.rect(2.25, 4.05, 20.63, 15.9)
    readonly property real k: fit ? Math.min(21.75 / ink.width, 16.75 / ink.height) : 1

    implicitWidth: size
    implicitHeight: size
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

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
        scale: root.size / 24 * root.k
        transformOrigin: Item.TopLeft
        x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale : 0
        y: root.fit ? (root.size - root.ink.height * scale) / 2 - root.ink.y * scale : 0
        preferredRendererType: Shape.GeometryRenderer
        // The speaker: filled, or, muted, its outline alone.
        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.5 / root.k
            joinStyle: ShapePath.RoundJoin
            fillColor: root.muted ? "transparent" : root.color
            PathSvg { path: "M3 9.5H6.5L11 5.2V18.8L6.5 14.5H3Z" }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 1 ? root.color : root.faint
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(4) }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 2 ? root.color : root.faint
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(7.5) }
        }
        ShapePath {
            strokeColor: root.muted ? "transparent" : root.waves >= 3 ? root.color : root.faint
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: root.wave(11) }
        }
        // Muted: a cross in front of it, where the waves were.
        ShapePath {
            strokeColor: root.muted ? root.color : "transparent"
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M15 9L21 15M21 9L15 15" }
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
                scale: root.size / 24 * root.k
                transformOrigin: Item.TopLeft
                x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale : 0
                y: root.fit ? (root.size - root.ink.height * scale) / 2 - root.ink.y * scale : 0
                preferredRendererType: Shape.GeometryRenderer
                // The speaker: filled, or, muted, its outline alone.
                ShapePath {
                    strokeColor: root.shade
                    strokeWidth: 1.5 / root.k
                    joinStyle: ShapePath.RoundJoin
                    fillColor: root.muted ? "transparent" : root.shade
                    PathSvg { path: "M3 9.5H6.5L11 5.2V18.8L6.5 14.5H3Z" }
                }
                ShapePath {
                    strokeColor: root.muted ? "transparent" : root.waves >= 1 ? root.shade : root.shadeFaint
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: root.wave(4) }
                }
                ShapePath {
                    strokeColor: root.muted ? "transparent" : root.waves >= 2 ? root.shade : root.shadeFaint
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: root.wave(7.5) }
                }
                ShapePath {
                    strokeColor: root.muted ? "transparent" : root.waves >= 3 ? root.shade : root.shadeFaint
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: root.wave(11) }
                }
                // Muted: a cross in front of it, where the waves were.
                ShapePath {
                    strokeColor: root.muted ? root.shade : "transparent"
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: "M15 9L21 15M21 9L15 15" }
                }
            }
        }
    }
}
