import QtQuick
import QtQuick.Window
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
    property color boltColor: color
    property real size: 20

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

    implicitWidth: Math.round(26 * u * dpr) / dpr
    implicitHeight: Math.round(size * dpr) / dpr
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.samples: 4
    // ADR 0281: one texel for each pixel of the screen, read as it is (a
    // smoothed layer went soft at a fractional scale such as 1.25).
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

    Shape {
        width: 26
        height: 24
        scale: root.u
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.GeometryRenderer
        // The body and its terminal.
        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.75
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
}
