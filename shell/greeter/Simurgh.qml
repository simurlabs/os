import QtQuick
import QtQuick.Window
import "Zafaran.js" as Z

// The Simurgh on the login screen (ADR 0072): the boot screen's bird, as
// Plymouth left it (whole, saffron, its halo lit), breathing slowly. It
// answers the field: a glint of gilt crosses it for each character typed,
// it shivers its wings at a wrong password, and at a good one it turns
// gilt and holds still (ADR 0074): from then on it is the picture the
// desktop's cover draws too (shell/greeter/HandoffCover.qml, `held` from its first
// frame), so the two are one. Only images move here (opacity, scale), so
// any GPU keeps up, and software rendering too. With motion reduced it
// stays still and the gilt of a good password shows at once.
//
// Its entrance (ADR 0077, `entrance`, the login screen only): over the
// bird exactly as the boot screen left it, a front of gilt light is drawn
// along its own lines, from the beak through the body to the tips of the
// wings and the plumes of the tail (art/trace-*.png, make-boot-art.py:
// each pixel lit in the order a pen inside the bird would reach it), the
// wings open a breath's width and settle, and then it breathes. It is
// light only: nothing waits for it, the field takes keys from the first
// frame, and Return (any phase but idle) ends it at once.
//
// The light of the hour (ADR 0082, `light`, the login screen only): while
// it waits, the bird and its halo take the hour's colour and strength
// (Zafaran.js `hours`, by the local clock). A change of light only: the
// saffron bird is drawn as always and the bird of each other hour over it
// at the opacity that makes the mix (Z.birdLayers); the halos each at its
// weight. It moves over Z.lightMs, at once with motion reduced; held (a
// good password, the cover) it lets the hour go, so the gilt bird and its
// halo are the same picture at every hour.
Item {
    id: bird

    // The theme's motion unit (Theme.motion: 160 ms, 0 when reduced).
    property int motion: 160
    readonly property bool still: motion === 0
    // Breathing, while the login screen waits.
    property bool breathing: true
    // A good password (Greeter.qml, launching), and the desktop's cover:
    // gilt, its halo steady, no breath, nothing moving.
    property bool held: false
    // The entrance (the login screen sets it; the desktop's cover never).
    property bool entrance: false
    // The hour's light (Z.hourLight), or null: the boot screen's saffron.
    property var light: null
    readonly property var lightNow: held || light === null ? Z.bootLight() : light
    // The light drawn: each hour's weight and the halo's strength, moving
    // together (one duration, one easing: the weights always sum to 1).
    readonly property int lightDuration: held ? motion * 3 : Z.lightMs
    property real wDay: lightNow.day
    property real wDawn: lightNow.dawn
    property real wDusk: lightNow.dusk
    property real wNight: lightNow.night
    property real glow: lightNow.glow
    Behavior on wDay { enabled: !bird.still; NumberAnimation { duration: bird.lightDuration; easing.type: Easing.InOutSine } }
    Behavior on wDawn { enabled: !bird.still; NumberAnimation { duration: bird.lightDuration; easing.type: Easing.InOutSine } }
    Behavior on wDusk { enabled: !bird.still; NumberAnimation { duration: bird.lightDuration; easing.type: Easing.InOutSine } }
    Behavior on wNight { enabled: !bird.still; NumberAnimation { duration: bird.lightDuration; easing.type: Easing.InOutSine } }
    Behavior on glow { enabled: !bird.still; NumberAnimation { duration: bird.lightDuration; easing.type: Easing.InOutSine } }
    readonly property var mix: ({ day: wDay, dawn: wDawn, dusk: wDusk, night: wNight, glow: glow })
    readonly property var hourWeights: [wDawn, wDusk, wNight]
    readonly property var hourNames: ["dawn", "dusk", "night"]
    // Where the light's front is along the bird's lines: 0 at the beak, 1
    // at the farthest tip; -1 when there is no entrance (any more).
    property real front: -1
    readonly property int traceBands: 16
    readonly property real traceSpacing: 1 / (traceBands - 1)
    readonly property bool entering: entranceRun.running
    // Ends the entrance where it is, in this frame: the light is gone and
    // the wings are at rest (Return, a wrong password, the cover).
    function stopEntrance() {
        entranceRun.stop();
        front = -1;
        body.fold = 1;
    }
    onBreathingChanged: if (!breathing) stopEntrance()
    onHeldChanged: if (held) stopEntrance()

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
        if (still || held)
            return;
        if (!glintRun.running || glintBand.at > 0.4)
            glintRun.restart();
    }
    function shiver() {
        if (still || held)
            return;
        shiverRun.restart();
    }

    // 0 to 1: the breath, a slow sine (the boot screen's halo breathes
    // every 4 s too).
    property real breath: 0
    SequentialAnimation on breath {
        running: !bird.still && bird.breathing && !bird.held && !bird.entering
        loops: Animation.Infinite
        NumberAnimation { from: 0; to: 1; duration: 2000; easing.type: Easing.InOutSine }
        NumberAnimation { from: 1; to: 0; duration: 2000; easing.type: Easing.InOutSine }
    }

    // The halo: saffron, and the hour's halos over it each at its weight
    // (with no hour, the saffron halo alone, as it always was).
    Item {
        id: halo
        x: -192 * bird.k
        y: -192 * bird.k
        width: haloSaffron.implicitWidth * bird.k
        height: haloSaffron.implicitHeight * bird.k
        transformOrigin: Item.Center
        opacity: (bird.held ? 0.75 : bird.glow + 0.15 * bird.breath) * Z.haloGain(bird.mix)
        scale: bird.held ? 1 : 1 + 0.02 * bird.breath
        Behavior on opacity { enabled: !bird.still; NumberAnimation { duration: bird.motion * 4; easing.type: Easing.OutCubic } }
        Behavior on scale { enabled: !bird.still; NumberAnimation { duration: bird.motion * 5; easing.type: Easing.OutCubic } }
        Image {
            id: haloSaffron
            anchors.fill: parent
            source: "art/halo-hd.png"
            smooth: true
            mipmap: true
            opacity: bird.wDay
        }
        Repeater {
            model: 3
            Image {
                required property int index
                anchors.fill: parent
                // Loaded only while its hour has a weight, off the first
                // frame's way.
                source: bird.hourWeights[index] > 0 ? "art/halo-" + bird.hourNames[index] + ".png" : ""
                asynchronous: true
                smooth: true
                mipmap: true
                opacity: bird.hourWeights[index]
            }
        }
    }

    // The bird, with its wings' shiver: a small turn about its foot that
    // dies away, and the wings drawn in a little. Never a shake.
    Item {
        id: body
        width: bird.width
        height: bird.height
        transformOrigin: Item.Bottom
        scale: bird.held ? 1 : 1 + 0.008 * bird.breath
        Behavior on scale { enabled: !bird.still && bird.held; NumberAnimation { duration: bird.motion * 2; easing.type: Easing.OutCubic } }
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
        // The hour's light: each other hour's bird over the saffron one.
        Repeater {
            model: 3
            Image {
                required property int index
                anchors.fill: parent
                source: bird.hourWeights[index] > 0 ? "art/simurgh-" + bird.hourNames[index] + ".svg" : ""
                sourceSize: bird.pixels
                asynchronous: true
                smooth: true
                opacity: Z.birdLayers(bird.mix)[index]
            }
        }
        // Its light: gilt over saffron when the password was good.
        Image {
            anchors.fill: parent
            source: "art/gilt.svg"
            sourceSize: bird.pixels
            smooth: true
            opacity: bird.held ? 1 : 0
            Behavior on opacity { enabled: !bird.still; NumberAnimation { duration: bird.motion * 3; easing.type: Easing.OutCubic } }
        }

        // The entrance's light: one image per band of the bird's lines,
        // each as bright as the front is near it, so their sum is one
        // front moving smoothly. Loaded off the first frame's way
        // (asynchronous); the entrance starts once every band is ready.
        Item {
            id: trace
            anchors.fill: parent
            visible: bird.front > -1
            property int ready: 0
            Repeater {
                model: bird.entrance && !bird.still ? bird.traceBands : 0
                Image {
                    required property int index
                    anchors.fill: parent
                    source: "art/trace-" + (index < 10 ? "0" : "") + index + ".png"
                    asynchronous: true
                    smooth: true
                    readonly property real lit: Math.max(0, 1 - Math.abs(bird.front - index * bird.traceSpacing) / bird.traceSpacing)
                    visible: lit > 0
                    opacity: lit
                    onStatusChanged: if (status === Image.Ready && ++trace.ready === bird.traceBands && bird.breathing && !bird.held) entranceRun.start()
                }
            }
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

    // The front runs the bird's lines in 2.2 s; as it reaches the wings
    // they open a little and settle; then the breath begins (from rest:
    // nothing jumps, the first frame is the boot screen's picture).
    ParallelAnimation {
        id: entranceRun
        NumberAnimation { target: bird; property: "front"; from: 0; to: 1 + bird.traceSpacing; duration: 2200; easing.type: Easing.InOutSine }
        SequentialAnimation {
            PauseAnimation { duration: 650 }
            NumberAnimation { target: body; property: "fold"; to: 1.012; duration: 420; easing.type: Easing.OutSine }
            NumberAnimation { target: body; property: "fold"; to: 0.997; duration: 460; easing.type: Easing.InOutSine }
            NumberAnimation { target: body; property: "fold"; to: 1; duration: 520; easing.type: Easing.OutCubic }
        }
        onFinished: {
            bird.front = -1;
            body.fold = 1;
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
