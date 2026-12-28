import QtQuick
import "Zafaran.js" as Z
import "Handoff.js" as H

// The desktop's cover as one still picture (ADR 0074 decision 3, ADR
// 0079): Zafaran night, the Simurgh held (gilt, still) where the login
// screen drew it, and under it the track and its fill. It is a screen's
// size and draws where Zafaran.layout says, as the login screen does.
//
// One component for every place this picture is drawn, so they are one
// picture: the desktop's cover when it has no picture of it made for this
// screen (HandoffCover.qml), and the two pictures the login screen makes
// of it while it waits for the password (CoverGrab.qml: the whole screen
// with the track empty, and the track's row full), which the cover then
// shows instead of drawing it again. Pure QtQuick, so tests/cover_test.sh
// draws it with Qt's own `qml` in a headless compositor.
Item {
    id: scene

    // The theme's motion unit (Theme.motion); 0 when reduced.
    property int motion: 160
    // How much of the track is filled, 0 to 1 (Handoff.shown).
    property real progress: 0
    // The bird and its track, or the night alone (the other screens).
    property bool bird: true
    // ADR 0358: the login screen's tint (Z.tint) and the Simurgh's SVGs in
    // it (Greeter.qml), so the cover is the frame the login screen left.
    property var tint: Z.tint("")
    property string mark: "art/simurgh.svg"
    property string giltMark: "art/gilt.svg"

    readonly property var layout: Z.layout(width, height)
    // Whole: no bird here, or the bird's every part drawn (Simurgh.ready).
    readonly property bool ready: !bird || (birdLoader.item !== null && birdLoader.item.ready)

    // Drawn once into a texture of the screen's pixels, and that texture
    // shown pixel for pixel (nearest, the item's size): the cover drawn, and
    // each picture made of it, are copies of one rendering, the same bytes
    // (a picture made by a grab of the scene itself differs from it by one
    // in the last bit along the track at ratio 2: tests/cover_test.sh).
    // Under a software scene graph there is no layer: Qt's software layer
    // draws nothing at a pixel ratio other than 1 (Qt 6.12: a HiDPI screen
    // drawn in software got a black cover and black pictures of it,
    // tests/greeter_tint_qml_test.sh at ratio 2), and QPainter draws the
    // scene and its grab alike without one, as the shell's icons do.
    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software
    layer.smooth: false

    Rectangle {
        anchors.fill: parent
        color: Z.night
    }
    // Made only where it is drawn: a screen without the bird loads none of
    // its images.
    Loader {
        id: birdLoader
        active: scene.bird
        x: scene.layout.x
        y: scene.layout.y
        width: scene.layout.width
        height: scene.layout.height
        sourceComponent: Simurgh {
            motion: scene.motion
            breathing: false
            held: true
            tint: scene.tint
            mark: scene.mark
            giltMark: scene.giltMark
        }
    }
    // The track and its fill, where the login screen's field became them
    // (Hairline.qml, Handoff.trackWidth).
    Item {
        id: track
        visible: scene.bird
        width: H.trackWidth(scene.layout)
        height: 1
        x: Math.round(scene.width / 2 - width / 2)
        y: scene.layout.lineY
        Line {
            anchors.fill: parent
            color: scene.tint.tinted ? scene.tint.accent : ""
            opacity: 0.3
        }
        Item {
            width: Math.round(track.width * scene.progress)
            height: 1
            clip: true
            Behavior on width { enabled: scene.motion > 0; NumberAnimation { duration: H.fillDuration(scene.motion); easing.type: Easing.OutCubic } }
            Line {
                width: track.width
                height: 1
                color: scene.tint.tinted ? scene.tint.accent : ""
            }
        }
    }
}
