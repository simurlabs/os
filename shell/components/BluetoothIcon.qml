import QtQuick
import QtQuick.Shapes

// Bluetooth (ADR 0272), in the bar's icon language (ADR 0268, 0269): one
// rune in every state, and what is around it says the state.
//   connected:  a dot on each side, the link made;
//   searching:  waves going out on the right (looking for devices);
//   on:         the rune alone;
//   off:        the rune faint, with one line across it.
// No number beside it. Smooth as every icon (ADR 0267).
Item {
    id: root
    property bool on: true
    property bool connected: false
    property bool searching: false
    property color color: "transparent"
    property real size: 20
    // In the bar (ADR 0284): drawn as large as fits one box, stroke
    // included: as wide as a line icon (2 to 22 on the 24 grid with its
    // stroke: 21.75) and as tall as the fitted speaker (16.75), the
    // status icons' row. Wide glyphs fill its width, a tall one (the
    // Bluetooth rune) its height, so none stands taller than the row.
    // Centred in a square of `size`; the strokes keep their width on
    // screen. Elsewhere it is drawn as it is.
    property bool fit: false
    // Its ink on its grid, stroke included, in every state: the rune's
    // height (its sharp ends reach past the round caps: 23.7 measured
    // drawn), and as wide as the searching waves on the right (to 24.2),
    // taken on both sides of the rune's middle (12), so the rune stays
    // put when a state adds the dots or the waves.
    readonly property rect ink: Qt.rect(-0.2, 0.15, 24.4, 23.7)
    readonly property real k: fit ? Math.min(21.75 / ink.width, 16.75 / ink.height) : 1

    readonly property string mode: !on ? "off" : connected ? "connected" : searching ? "searching" : "on"
    readonly property color faint: Qt.rgba(color.r, color.g, color.b, 0.45)

    implicitWidth: size
    implicitHeight: size
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    layer.smooth: true

    Shape {
        width: 24
        height: 24
        scale: root.size / 24 * root.k
        transformOrigin: Item.TopLeft
        x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale : 0
        y: root.fit ? (root.size - root.ink.height * scale) / 2 - root.ink.y * scale : 0
        preferredRendererType: Shape.GeometryRenderer
        // The rune.
        ShapePath {
            strokeColor: root.mode === "off" ? root.faint : root.color
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            fillColor: "transparent"
            PathSvg { path: "M7 7L17 17L12 22V2L17 7L7 17" }
        }
        // Connected: a dot on each side.
        ShapePath {
            strokeWidth: -1
            fillColor: root.mode === "connected" ? root.color : "transparent"
            PathSvg { path: "M2.4 12A1.5 1.5 0 1 0 5.4 12A1.5 1.5 0 1 0 2.4 12ZM18.6 12A1.5 1.5 0 1 0 21.6 12A1.5 1.5 0 1 0 18.6 12Z" }
        }
        // Searching: waves going out on the right.
        ShapePath {
            strokeColor: root.mode === "searching" ? root.color : "transparent"
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M19.2 9.6A3.4 3.4 0 0 1 19.2 14.4M21.4 7.4A6.5 6.5 0 0 1 21.4 16.6" }
        }
        // Off: one line across it.
        ShapePath {
            strokeColor: root.mode === "off" ? root.color : "transparent"
            strokeWidth: 1.75 / root.k
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M4 3L20 21" }
        }
    }
}
