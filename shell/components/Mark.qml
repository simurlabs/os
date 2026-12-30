import QtQuick
import QtQuick.Shapes
import qs.services
import "Marks.js" as Marks

// One mark of the Install page (ADR 0365): an app's own sign in one
// colour. `name` is an apps.json "icon": "mark:<slug>" (Simple Icons:
// CC0, or the logo's own licence, ADR 0373), "symbolic:<app>" (the app's own symbolic icon), "glyph:<name>"
// (drawn for Simurvan), each a path in Marks.js, or "letters:<text>" set
// in the theme's font. The drawing is fitted to its own box at `size`,
// a wide one a little larger so it reads as heavy as a square one.
Item {
    id: root
    property string name: ""
    property color color: Theme.text
    property real size: 19

    readonly property var m: Marks.get(root.name)
    readonly property string letters: root.name.startsWith("letters:") ? root.name.slice(8) : ""
    readonly property real boxX: root.m ? root.m[0][0] : 0
    readonly property real boxY: root.m ? root.m[0][1] : 0
    readonly property real boxW: root.m ? Math.max(root.m[0][2], 0.001) : 1
    readonly property real boxH: root.m ? Math.max(root.m[0][3], 0.001) : 1
    readonly property real boost: root.boxW > root.boxH * 1.25 ? 1.12 : 1
    readonly property real k: root.size * root.boost / Math.max(root.boxW, root.boxH)

    // As wide as the drawing: a boosted wide mark is wider than `size`,
    // and its layer draws only inside the item.
    implicitWidth: Math.ceil(root.size * root.boost)
    implicitHeight: root.size

    // Smooth edges as Icon.qml draws them (ADR 0267), on the drawing
    // alone: letters may run past the item and are never cut by a layer.
    Item {
        id: drawing
        anchors.fill: parent
        visible: root.m !== null
        layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
        layer.samples: 4
        layer.smooth: true

        Shape {
            width: root.boxX + root.boxW
            height: root.boxY + root.boxH
            scale: root.k
            transformOrigin: Item.TopLeft
            x: root.width / 2 - (root.boxX + root.boxW / 2) * root.k
            y: root.height / 2 - (root.boxY + root.boxH / 2) * root.k
            preferredRendererType: Shape.GeometryRenderer
            ShapePath {
                strokeColor: "transparent"
                strokeWidth: 0
                fillColor: root.color
                fillRule: root.m && root.m[1] ? ShapePath.OddEvenFill : ShapePath.WindingFill
                PathSvg {
                    path: root.m ? root.m[2] : ""
                }
            }
        }
    }
    Text {
        anchors.centerIn: parent
        visible: root.m === null && root.letters !== ""
        text: root.letters
        color: root.color
        font.family: Theme.font
        font.pixelSize: Math.round(root.size * (root.letters.length > 2 ? 0.66 : 0.8))
        font.weight: Font.DemiBold
    }
}
