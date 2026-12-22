import QtQuick
import QtQuick.Shapes

// Wi-Fi as a filled fan (ADR 0268): the whole fan faint, the part the
// signal reaches lit, `level` 0..3; beside it, small and raised, the band
// the radio is on ("2.4", "5", "6"), when known. Off or disconnected shows
// wifi-off. Smooth as every icon (ADR 0267).
Item {
    id: root
    property int level: 3
    property bool off: false
    property color color: "transparent"
    property real size: 20
    // "2.4", "5", "6" or "" (unknown, or not shown).
    property string band: ""
    // The band's type: the shell's font (Theme.font) from where it is used.
    property string font: ""

    readonly property bool showBand: !off && band !== ""
    implicitWidth: size + (showBand ? bandText.implicitWidth + 1 : 0)
    implicitHeight: size

    // The fan of radius r on the 24-unit grid, its point at the bottom.
    function fan(r) {
        const d = r * Math.SQRT1_2;
        const x0 = (12 - d).toFixed(2), x1 = (12 + d).toFixed(2), y = (20.5 - d).toFixed(2);
        return "M12 20.5L" + x0 + " " + y + "A" + r + " " + r + " 0 0 1 " + x1 + " " + y + "Z";
    }
    readonly property var radii: [0, 7, 11.75, 16.5]

    Icon {
        visible: root.off
        name: "wifi-off"
        color: root.color
        size: root.size
    }

    Item {
        visible: !root.off
        width: root.size
        height: root.size
        layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
        layer.samples: 4
        layer.smooth: true
        Shape {
            width: 24
            height: 24
            scale: root.size / 24
            transformOrigin: Item.TopLeft
            preferredRendererType: Shape.GeometryRenderer
            // The whole fan, faint, so its shape always reads.
            ShapePath {
                strokeColor: Qt.rgba(root.color.r, root.color.g, root.color.b, 0.28)
                strokeWidth: 1.5
                joinStyle: ShapePath.RoundJoin
                fillColor: Qt.rgba(root.color.r, root.color.g, root.color.b, 0.28)
                PathSvg { path: root.fan(root.radii[3]) }
            }
            // As far as the signal reaches, lit.
            ShapePath {
                strokeColor: root.level > 0 ? root.color : "transparent"
                strokeWidth: 1.5
                joinStyle: ShapePath.RoundJoin
                fillColor: root.level > 0 ? root.color : "transparent"
                PathSvg { path: root.fan(root.radii[Math.max(1, Math.min(3, root.level))]) }
            }
        }
    }

    Text {
        id: bandText
        visible: root.showBand
        x: root.size + 1
        y: -1
        text: root.band
        color: root.color
        font.family: root.font
        font.features: { "tnum": 1 }
        font.pixelSize: Math.max(7, Math.round(root.size * 0.5))
        font.weight: Font.Bold
    }
}
