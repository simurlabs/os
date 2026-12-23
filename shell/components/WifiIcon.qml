import QtQuick
import QtQuick.Window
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
    property real size: 20

    // Whole screen pixels at any scale (ADR 0281).
    implicitWidth: Math.round(size * dpr) / dpr
    implicitHeight: Math.round(size * dpr) / dpr
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    // ADR 0281: one texel for each pixel of the screen, read as it is. At a
    // fractional scale (1.25) a smoothed layer was resampled across pixel
    // edges and the icon came out soft; the size is snapped to whole
    // screen pixels and the texture read without smoothing.
    // The window's own ratio (1.25), not the screen's whole number above
    // it (Screen.devicePixelRatio can say 2 for a window drawn at 1.25).
    Loader {
        id: windowRatio
        source: "WindowRatio.qml"
    }
    readonly property real dpr: windowRatio.item && windowRatio.item.ratio > 0 ? windowRatio.item.ratio : (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1)
    // Shown at its own size, the layer is read texel for texel; scaled by
    // a parent (a press, the bar's shrink) it is smoothed, so no row or
    // column is skipped while it moves.
    readonly property real sceneScale: {
        let s = root.scale;
        for (let p = root.parent; p; p = p.parent)
            s *= p.scale;
        return s;
    }
    layer.textureSize: Qt.size(Math.round(width * dpr), Math.round(height * dpr))
    layer.smooth: Math.abs(root.sceneScale - 1) > 0.001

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
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.GeometryRenderer
        // The whole fan: faint and filled, or, off, its outline alone.
        ShapePath {
            strokeColor: root.off ? root.color : root.faint
            strokeWidth: 1.5
            joinStyle: ShapePath.RoundJoin
            fillColor: root.off ? "transparent" : root.faint
            PathSvg { path: root.fan(root.radii[3]) }
        }
        // As far as the signal reaches, lit.
        ShapePath {
            strokeColor: !root.off && root.level > 0 ? root.color : "transparent"
            strokeWidth: 1.5
            joinStyle: ShapePath.RoundJoin
            fillColor: !root.off && root.level > 0 ? root.color : "transparent"
            PathSvg { path: root.fan(root.radii[Math.max(1, Math.min(3, root.level))]) }
        }
        // Off: one line across it.
        ShapePath {
            strokeColor: root.off ? root.color : "transparent"
            strokeWidth: 1.75
            capStyle: ShapePath.RoundCap
            fillColor: "transparent"
            PathSvg { path: "M4 3L20 21" }
        }
    }
}
