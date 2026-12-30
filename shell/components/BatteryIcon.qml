import QtQuick
import QtQuick.Shapes

// The battery (ADR 0270), as the Wi-Fi fan and the speaker (ADR 0268,
// 0269): the body outlined, its inside faint and filled from the left to
// the exact charge. Plugged in, a bolt sits in the middle, cut out of the
// charge where they meet, so it reads on any level; while charging the
// charge and the bolt take `boltColor`. Low is the cell's colour (the
// bar's danger ink).
// Smooth as every icon (ADR 0267).
Item {
    id: root
    property real percent: 100
    // Charging now.
    property bool charging: false
    // On the charger, charging or not (full, or held by a charge limit).
    property bool plugged: charging
    property color color: "transparent"
    // ADR 0377: a shade under the strokes (transparent: none).
    property color shade: "transparent"
    readonly property color shadeFaint: Qt.rgba(shade.r, shade.g, shade.b, shade.a * 0.5)
    property color boltColor: color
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
    readonly property rect ink: Qt.rect(1.13, 4.63, 23.12, 14.75)
    readonly property real k: fit ? Math.min(21.75 / ink.width, 16.75 / ink.height) : 1

    readonly property real u: size / 24
    readonly property real level: Math.max(0, Math.min(100, percent)) / 100
    // The inside on the 26 x 24 grid, and how far the charge reaches.
    readonly property real ix: 3.75
    readonly property real iy: 7.75
    readonly property real iw: 15.75
    readonly property real ih: 8.5
    // Exactly the charge: every percent moves it, 1% included.
    readonly property real fillW: iw * level
    readonly property string bolt: "M13.4 6.6L7.9 13H11.3L10.1 17.4L15.6 11H12.2Z"
    readonly property color faint: Qt.rgba(color.r, color.g, color.b, 0.22)

    function rect(x, y, w, h) {
        return "M" + x.toFixed(2) + " " + y.toFixed(2) + "H" + (x + w).toFixed(2) + "V" + (y + h).toFixed(2) + "H" + x.toFixed(2) + "Z";
    }

    implicitWidth: fit ? size : 26 * u
    implicitHeight: size
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

    Shape {
        width: 26
        height: 24
        scale: root.u * root.k
        transformOrigin: Item.TopLeft
        x: root.fit ? (root.implicitWidth - root.ink.width * scale) / 2 - root.ink.x * scale : 0
        y: root.fit ? (root.implicitHeight - root.ink.height * scale) / 2 - root.ink.y * scale : 0
        preferredRendererType: Shape.GeometryRenderer
        // The body and its terminal.
        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.75 / root.k
            joinStyle: ShapePath.RoundJoin
            fillColor: "transparent"
            PathSvg { path: "M4 5.5H19.25Q21.25 5.5 21.25 7.5V16.5Q21.25 18.5 19.25 18.5H4Q2 18.5 2 16.5V7.5Q2 5.5 4 5.5Z" }
        }
        ShapePath {
            strokeWidth: -1
            fillColor: root.color
            PathSvg { path: "M22.5 10H23.25Q24.25 10 24.25 11V13Q24.25 14 23.25 14H22.5Z" }
        }
        // The empty part, faint.
        ShapePath {
            strokeWidth: -1
            fillColor: root.faint
            PathSvg { path: root.fillW < root.iw ? root.rect(root.ix + root.fillW, root.iy, root.iw - root.fillW, root.ih) : "M0 0Z" }
        }
        // The charge, with the bolt cut out where they meet and solid
        // where it is over the empty part; while charging, in boltColor.
        ShapePath {
            strokeWidth: -1
            fillColor: root.charging ? root.boltColor : root.color
            fillRule: ShapePath.OddEvenFill
            PathSvg { path: (root.fillW > 0 ? root.rect(root.ix, root.iy, root.fillW, root.ih) : "") + (root.plugged ? root.bolt : "") + (root.fillW > 0 || root.plugged ? "" : "M0 0Z") }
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
                width: 26
                height: 24
                scale: root.u * root.k
                transformOrigin: Item.TopLeft
                x: root.fit ? (root.implicitWidth - root.ink.width * scale) / 2 - root.ink.x * scale : 0
                y: root.fit ? (root.implicitHeight - root.ink.height * scale) / 2 - root.ink.y * scale : 0
                preferredRendererType: Shape.GeometryRenderer
                // The body and its terminal.
                ShapePath {
                    strokeColor: root.shade
                    strokeWidth: 1.75 / root.k
                    joinStyle: ShapePath.RoundJoin
                    fillColor: "transparent"
                    PathSvg { path: "M4 5.5H19.25Q21.25 5.5 21.25 7.5V16.5Q21.25 18.5 19.25 18.5H4Q2 18.5 2 16.5V7.5Q2 5.5 4 5.5Z" }
                }
                ShapePath {
                    strokeWidth: -1
                    fillColor: root.shade
                    PathSvg { path: "M22.5 10H23.25Q24.25 10 24.25 11V13Q24.25 14 23.25 14H22.5Z" }
                }
                // The empty part, faint.
                ShapePath {
                    strokeWidth: -1
                    fillColor: root.shadeFaint
                    PathSvg { path: root.fillW < root.iw ? root.rect(root.ix + root.fillW, root.iy, root.iw - root.fillW, root.ih) : "M0 0Z" }
                }
                // The charge, with the bolt cut out where they meet and solid
                // where it is over the empty part; while charging, in boltColor.
                ShapePath {
                    strokeWidth: -1
                    fillColor: root.charging ? root.shade : root.shade
                    fillRule: ShapePath.OddEvenFill
                    PathSvg { path: (root.fillW > 0 ? root.rect(root.ix, root.iy, root.fillW, root.ih) : "") + (root.plugged ? root.bolt : "") + (root.fillW > 0 || root.plugged ? "" : "M0 0Z") }
                }
            }
        }
    }
}
