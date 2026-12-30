import QtQuick
import QtQuick.Shapes
import "PixelSnap.js" as PixelSnap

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
    // ADR 0377: a shade under it (transparent: none).
    property color shade: "transparent"
    readonly property color shadeFaint: Qt.rgba(shade.r, shade.g, shade.b, shade.a * 0.5)
    property real size: 20
    // In the bar (ADR 0284, 0347): fitted, centred in a square of `size`,
    // its height set by eye (see `k`); the strokes keep their width on
    // screen, as the line icons'. Elsewhere it is drawn as it is.
    property bool fit: false
    // Fitted, its ink's share of the box's height; the bar gives
    // Theme.barGlyphTall (ADR 0347).
    property real tall: 15 / 16
    // Its ink on its grid, stroke included, in every state: the rune's
    // height (its sharp ends reach past the round caps: 23.7 measured
    // drawn), and as wide as the searching waves on the right (to 24.2),
    // taken on both sides of the rune's middle (12), so the rune stays
    // put when a state adds the dots or the waves.
    readonly property rect ink: Qt.rect(-0.2, 0.15, 24.4, 23.7)
    // Fitted, it is matched by eye (ADR 0347, Saman: capped at the wide
    // icons' row it read smaller than the rest): its ink is
    // `tall` of the box tall (Theme.barGlyphTall, 15 of 16 px), so the thin rune
    // weighs as the line icons beside it; the searching waves still fit
    // the box's width (24.4 x 0.949 = 23.2 of 24).
    readonly property real k: fit ? tall * 24 / ink.height : 1
    // Its stem (x 12 on its grid) on a screen pixel's middle when fitted,
    // so the upright stroke is crisp at any scale; never more than half a
    // screen pixel (ADR 0347). `ratio` is its window's screen pixels to a
    // logical one (1.25 at 125%), which the bar gives; `origin` is where
    // it sits in its window, a binding that follows every parent that
    // moves (as SimurghLogo's offset).
    property real ratio: 1
    readonly property real origin: {
        let x = 0;
        for (let i = root; i; i = i.parent)
            x += i.x;
        return x;
    }
    readonly property real stemX: fit ? (size - ink.width * size / 24 * k) / 2 - ink.x * size / 24 * k + 12 * size / 24 * k : 0
    readonly property real snap: fit ? PixelSnap.shift(origin + stemX, ratio) : 0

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
        x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale + root.snap : 0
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
                width: 24
                height: 24
                scale: root.size / 24 * root.k
                transformOrigin: Item.TopLeft
                x: root.fit ? (root.size - root.ink.width * scale) / 2 - root.ink.x * scale + root.snap : 0
                y: root.fit ? (root.size - root.ink.height * scale) / 2 - root.ink.y * scale : 0
                preferredRendererType: Shape.GeometryRenderer
                // The rune.
                ShapePath {
                    strokeColor: root.mode === "off" ? root.shadeFaint : root.shade
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    joinStyle: ShapePath.RoundJoin
                    fillColor: "transparent"
                    PathSvg { path: "M7 7L17 17L12 22V2L17 7L7 17" }
                }
                // Connected: a dot on each side.
                ShapePath {
                    strokeWidth: -1
                    fillColor: root.mode === "connected" ? root.shade : "transparent"
                    PathSvg { path: "M2.4 12A1.5 1.5 0 1 0 5.4 12A1.5 1.5 0 1 0 2.4 12ZM18.6 12A1.5 1.5 0 1 0 21.6 12A1.5 1.5 0 1 0 18.6 12Z" }
                }
                // Searching: waves going out on the right.
                ShapePath {
                    strokeColor: root.mode === "searching" ? root.shade : "transparent"
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: "M19.2 9.6A3.4 3.4 0 0 1 19.2 14.4M21.4 7.4A6.5 6.5 0 0 1 21.4 16.6" }
                }
                // Off: one line across it.
                ShapePath {
                    strokeColor: root.mode === "off" ? root.shade : "transparent"
                    strokeWidth: 1.75 / root.k
                    capStyle: ShapePath.RoundCap
                    fillColor: "transparent"
                    PathSvg { path: "M4 3L20 21" }
                }
            }
        }
    }
}
