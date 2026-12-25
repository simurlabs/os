import QtQuick
import QtQuick.Shapes
import qs.services
import "FingerprintPrint.js" as Print

// The print the Fingerprint room draws (ADR 0325): a whorl, its ridges
// cut into five parts of the finger (FingerprintPrint.js, written by
// packaging/art/make-fingerprint.py). The parts read are drawn in the
// accent; the part to lay next glows softly, in the danger colour after a
// touch that was not used; the rest are faint. With reduced motion
// (Theme.reducedMotion) nothing moves: the parts change at once and the
// next part holds a steady half light. Drawn as every shape in the shell
// is (ADR 0267): the geometry renderer, into a 4x multisampled layer on
// the GPU, none under a software scene graph.
Item {
    id: root
    // The parts read (0 to 5), the part to lay next (-1: none), and whether
    // the last touch was not used.
    property int read: 0
    property int next: -1
    property bool wrong: false

    implicitWidth: Print.width
    implicitHeight: Print.height

    // Each part's ridges as one path.
    readonly property var paths: [0, 1, 2, 3, 4].map(z => Print.pieces.filter(p => p.z === z).map(p => p.d).join(" "))
    readonly property real stroke: 2.6

    // Every ridge, faint: the whole print is there from the start.
    Shape {
        anchors.fill: parent
        preferredRendererType: Shape.GeometryRenderer
        layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
        layer.samples: 4
        layer.smooth: true
        ShapePath {
            strokeColor: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.2)
            strokeWidth: root.stroke
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg {
                path: root.paths.join(" ")
            }
        }
    }
    Repeater {
        model: 5
        Shape {
            id: part
            required property int index
            readonly property bool lit: index < root.read
            readonly property bool waiting: index === root.next
            anchors.fill: parent
            preferredRendererType: Shape.GeometryRenderer
            layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
            layer.samples: 4
            layer.smooth: true
            opacity: lit ? 1 : (waiting && Theme.reducedMotion ? 0.5 : 0)
            Behavior on opacity {
                enabled: !Theme.reducedMotion
                OpacityAnimator {
                    duration: 420
                    easing.type: Easing.OutCubic
                }
            }
            ShapePath {
                strokeColor: part.waiting && root.wrong ? Theme.danger : Theme.accent
                Behavior on strokeColor {
                    enabled: !Theme.reducedMotion
                    ColorAnimation {
                        duration: 240
                    }
                }
                strokeWidth: root.stroke
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                PathSvg {
                    path: root.paths[part.index]
                }
            }
            // The part to lay next breathes, between a third and two thirds.
            SequentialAnimation {
                running: part.waiting && !Theme.reducedMotion
                loops: Animation.Infinite
                OpacityAnimator {
                    target: part
                    from: 0.3
                    to: 0.65
                    duration: 1100
                    easing.type: Easing.InOutSine
                }
                OpacityAnimator {
                    target: part
                    from: 0.65
                    to: 0.3
                    duration: 1100
                    easing.type: Easing.InOutSine
                }
                onRunningChanged: if (!running)
                    part.opacity = Qt.binding(() => part.lit ? 1 : (part.waiting && Theme.reducedMotion ? 0.5 : 0))
            }
        }
    }
}
