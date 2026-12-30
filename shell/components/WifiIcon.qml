import QtQuick
import QtQuick.Shapes

// Wi-Fi as a fan (ADR 0268), its point at the bottom: the whole fan faint
// and lit from the point as far as the signal reaches, `level` 0..3. Off
// or disconnected it keeps its shape, empty inside, with one line across
// it. Smooth as every icon (ADR 0267).
Item {
    id: root
    property int level: 3
    property bool off: false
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
    readonly property rect ink: Qt.rect(-0.42, 3.25, 24.84, 18)
    readonly property real k: fit ? Math.min(21.75 / ink.width, 16.75 / ink.height) : 1

    implicitWidth: size
    implicitHeight: size
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

    // The fan of radius r on the 24-unit grid, its point at the bottom.
    function fan(r) {
        const d = r * Math.SQRT1_2;
        const x0 = (12 - d).toFixed(2), x1 = (12 + d).toFixed(2), y = (20.5 - d).toFixed(2);
        return "M12 20.5L" + x0 + " " + y + "A" + r + " " + r + " 0 0 1 " + x1 + " " + y + "Z";
    }
    readonly property var radii: [0, 7, 11.75, 16.5]
    readonly property color faint: Qt.rgba(color.r, color.g, color.b, 0.28)

    Shape {
        width: 24
        height: 24
        scale: root.size / 24 * root.k
        transformOrigin: Item.TopLeft
        x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale : 0
        y: root.fit ? (root.size - root.ink.height * scale) / 2 - root.ink.y * scale : 0
        preferredRendererType: Shape.GeometryRenderer
        // The whole fan: faint and filled, or, off, its outline alone.
        ShapePath {
            strokeColor: root.off ? root.color : root.faint
            strokeWidth: 1.5 / root.k
            joinStyle: ShapePath.RoundJoin
            fillColor: root.off ? "transparent" : root.faint
            PathSvg { path: root.fan(root.radii[3]) }
        }
        // As far as the signal reaches, lit.
        ShapePath {
            strokeColor: !root.off && root.level > 0 ? root.color : "transparent"
            strokeWidth: 1.5 / root.k
            joinStyle: ShapePath.RoundJoin
            fillColor: !root.off && root.level > 0 ? root.color : "transparent"
            PathSvg { path: root.fan(root.radii[Math.max(1, Math.min(3, root.level))]) }
        }
        // Off: one line across it.
        ShapePath {
            strokeColor: root.off ? root.color : "transparent"
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M4 3L20 21" }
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
                // The whole fan: faint and filled, or, off, its outline alone.
                ShapePath {
                    strokeColor: root.off ? root.shade : root.shadeFaint
                    strokeWidth: 1.5 / root.k
                    joinStyle: ShapePath.RoundJoin
                    fillColor: root.off ? "transparent" : root.shadeFaint
                    PathSvg { path: root.fan(root.radii[3]) }
                }
                // As far as the signal reaches, lit.
                ShapePath {
                    strokeColor: !root.off && root.level > 0 ? root.shade : "transparent"
                    strokeWidth: 1.5 / root.k
                    joinStyle: ShapePath.RoundJoin
                    fillColor: !root.off && root.level > 0 ? root.shade : "transparent"
                    PathSvg { path: root.fan(root.radii[Math.max(1, Math.min(3, root.level))]) }
                }
                // Off: one line across it.
                ShapePath {
                    strokeColor: root.off ? root.shade : "transparent"
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: "M4 3L20 21" }
                }
            }
        }
    }
}
