import QtQuick

// The hairline's one row (ADR 0072, 0179): art/line.png, saffron, fading
// in from both ends; or, when the login screen wears a theme's accent (ADR
// 0358), the same fade in that colour, drawn by Qt as a gradient (no
// picture to tint, any scale, software rendering too). `color` "" is the
// picture, exactly as before.
Item {
    id: line

    property string color: ""
    property string picture: "art/line.png"
    readonly property bool tinted: color !== ""
    readonly property color base: tinted ? color : "#000000"
    function at(a) {
        return Qt.rgba(line.base.r, line.base.g, line.base.b, a);
    }

    Image {
        anchors.fill: parent
        visible: !line.tinted
        source: line.tinted ? "" : line.picture
        smooth: true
    }
    // art/line.png's alpha along its length (make-boot-art.py), sampled.
    Rectangle {
        anchors.fill: parent
        visible: line.tinted
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: line.at(0) }
            GradientStop { position: 0.063; color: line.at(0.094) }
            GradientStop { position: 0.125; color: line.at(0.318) }
            GradientStop { position: 0.188; color: line.at(0.592) }
            GradientStop { position: 0.25; color: line.at(0.843) }
            GradientStop { position: 0.313; color: line.at(0.988) }
            GradientStop { position: 0.375; color: line.at(1) }
            GradientStop { position: 0.625; color: line.at(1) }
            GradientStop { position: 0.688; color: line.at(0.988) }
            GradientStop { position: 0.75; color: line.at(0.843) }
            GradientStop { position: 0.813; color: line.at(0.592) }
            GradientStop { position: 0.876; color: line.at(0.318) }
            GradientStop { position: 0.938; color: line.at(0.094) }
            GradientStop { position: 1.0; color: line.at(0) }
        }
    }
}
