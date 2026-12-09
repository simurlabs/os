import QtQuick
import QtQuick.Window

// The Simurgh on the login screen (ADR 0072): the boot screen's bird, as
// Plymouth left it (whole, saffron, its halo lit), breathing slowly. It
// answers the field: a glint of gilt crosses it for each character typed,
// it shivers its wings at a wrong password, and at a good one its light
// rises and spreads. Only images move here (opacity, position, scale), so
// any GPU keeps up, and software rendering too. With motion reduced it
// stays still and only the light of a good password shows, at once.
Item {
    id: bird

    // The theme's motion unit (Theme.motion: 160 ms, 0 when reduced).
    property int motion: 160
    readonly property bool still: motion === 0
    // Breathing, while the login screen waits.
    property bool breathing: true
    // A good password: the light rises (Greeter.qml, launching).
    property bool rising: false

    // The halo's image is the bird's own scale with 192 pixels of room for
    // its blur on each side (make-boot-art.py, halo-hd.png).
    readonly property real k: width / 747
    // The bird is drawn from its SVG at the screen's own pixels: sharp at
    // any size and at scale 2, never a bitmap scaled.
    readonly property size pixels: Qt.size(Math.ceil(width * Screen.devicePixelRatio), Math.ceil(height * Screen.devicePixelRatio))

    // A glint for each key; one already a third of the way across goes on
    // and the next starts behind it, so fast typing is a stream of light,
    // never a glint jumping back to the tail.
    function glint() {
        if (still || rising)
            return;
        if (!glintRun.running || glintBand.at > 0.4)
            glintRun.restart();
    }
    function shiver() {
        if (still || rising)
            return;
        shiverRun.restart();
    }

    // 0 to 1: the breath, a slow sine (the boot screen's halo breathes
    // every 4 s too).
    property real breath: 0
    SequentialAnimation on breath {
        running: !bird.still && bird.breathing && !bird.rising
        loops: Animation.Infinite
        NumberAnimation { from: 0; to: 1; duration: 2000; easing.type: Easing.InOutSine }
        NumberAnimation { from: 1; to: 0; duration: 2000; easing.type: Easing.InOutSine }
    }

    Image {
        id: halo
        source: "art/halo-hd.png"
        x: -192 * bird.k
        y: -192 * bird.k
        width: implicitWidth * bird.k
        height: implicitHeight * bird.k
        smooth: true
        mipmap: true
        transformOrigin: Item.Center
        opacity: bird.rising ? 1 : 0.6 + 0.15 * bird.breath
        scale: bird.rising ? 2.6 : 1 + 0.02 * bird.breath
        Behavior on opacity { enabled: !bird.still; NumberAnimation { duration: bird.motion * 4; easing.type: Easing.OutCubic } }
        Behavior on scale { enabled: !bird.still; NumberAnimation { duration: bird.motion * 5; easing.type: Easing.OutCubic } }
    }

    // The bird, with its wings' shiver: a small turn about its foot that
    // dies away, and the wings drawn in a little. Never a shake.
    Item {
        id: body
        width: bird.width
        height: bird.height
        y: bird.rising ? -bird.height * 0.05 : 0
        Behavior on y { enabled: !bird.still; NumberAnimation { duration: bird.motion * 5; easing.type: Easing.OutCubic } }
        transformOrigin: Item.Bottom
        scale: 1 + 0.008 * bird.breath
        property real turn: 0
        property real fold: 1
        transform: [
            Rotation { origin.x: body.width / 2; origin.y: body.height; angle: body.turn },
            Scale { origin.x: body.width / 2; origin.y: body.height; xScale: body.fold }
        ]

        Image {
            anchors.fill: parent
            source: "art/simurgh.svg"
            sourceSize: bird.pixels
            smooth: true
        }
        // Its light: gilt over saffron when the password was good.
        Image {
            anchors.fill: parent
            source: "art/gilt.svg"
            sourceSize: bird.pixels
            smooth: true
            opacity: bird.rising ? 1 : 0
            Behavior on opacity { enabled: !bird.still; NumberAnimation { duration: bird.motion * 3; easing.type: Easing.OutCubic } }
        }

        // The glint: a band of the gilt bird, seen through three windows
        // of falling width, crossing the bird once from tail to crest.
        Item {
            id: glintBand
            property real at: -1
            readonly property real band: bird.width * 0.16
            visible: at > -1 && at < 1.2
            anchors.fill: parent
            Repeater {
                model: [1, 0.6, 0.3]
                Item {
                    required property real modelData
                    readonly property real w: glintBand.band * modelData
                    x: -glintBand.band + glintBand.at * (bird.width + glintBand.band) + (glintBand.band - w) / 2
                    width: w
                    height: bird.height
                    clip: true
                    opacity: 0.28
                    Image {
                        x: -parent.x
                        width: bird.width
                        height: bird.height
                        source: "art/gilt.svg"
                        sourceSize: bird.pixels
                        smooth: true
                    }
                }
            }
        }
    }

    NumberAnimation {
        id: glintRun
        target: glintBand
        property: "at"
        from: 0
        to: 1.2
        duration: 700
        easing.type: Easing.OutQuad
    }

    SequentialAnimation {
        id: shiverRun
        ParallelAnimation {
            NumberAnimation { target: body; property: "turn"; to: 1.3; duration: 90; easing.type: Easing.OutSine }
            NumberAnimation { target: body; property: "fold"; to: 0.985; duration: 120; easing.type: Easing.OutSine }
        }
        NumberAnimation { target: body; property: "turn"; to: -1.0; duration: 140; easing.type: Easing.InOutSine }
        NumberAnimation { target: body; property: "turn"; to: 0.55; duration: 150; easing.type: Easing.InOutSine }
        ParallelAnimation {
            NumberAnimation { target: body; property: "turn"; to: -0.2; duration: 160; easing.type: Easing.InOutSine }
            NumberAnimation { target: body; property: "fold"; to: 1; duration: 260; easing.type: Easing.OutCubic }
        }
        NumberAnimation { target: body; property: "turn"; to: 0; duration: 180; easing.type: Easing.OutSine }
    }
}
