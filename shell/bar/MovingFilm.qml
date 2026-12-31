import QtQuick
import QtMultimedia
import "../services/MotionLogic.js" as Logic

// A theme's film (ADR 0355): its intro once, then its loop over and over,
// muted, filling the screen. Hardware decoding where the platform has
// it (QtMultimedia's FFmpeg backend picks VA-API or another). Paused
// when the wallpaper is frozen; a film that fails says so and is hidden,
// and so is an intro with no loop once it has ended (Qt clears the video
// at its end): the picture under it shows again (CodeRabbit on #421).
Item {
    id: root
    property string intro: ""
    property string loop: ""
    property bool paused: false
    // Playing (or paused on a frame it has drawn), never failed or ended.
    // `started` is the first frame the sink was given, not the player's
    // state (ADR 0398, fast paths): between "playing" and a decoded frame the output
    // is empty, and the layer over the picture would show it, a black
    // flash on every film start. Until the frame is there the picture
    // under it, the film's still, is what is seen.
    readonly property bool playing: !failed && started && !ended
    property bool failed: false
    // An intro with no loop that has played to its end.
    property bool ended: false
    property bool started: false
    property bool inIntro: root.intro !== ""

    // A new film starts afresh (review on #415): an earlier one's failure
    // is forgotten, and it plays only while the wallpaper is not frozen.
    function reset() {
        root.failed = false;
        root.started = false;
        root.ended = false;
        root.inIntro = root.intro !== "";
        if (!root.paused)
            player.play();
    }
    onIntroChanged: root.reset()
    onLoopChanged: root.reset()
    // An ended intro stays ended: a resume (a window closed) does not play
    // it again.
    onPausedChanged: if (!root.ended)
        root.paused ? player.pause() : player.play()

    MediaPlayer {
        id: player
        source: root.inIntro ? "file://" + root.intro : (root.loop !== "" ? "file://" + root.loop : "")
        loops: root.inIntro ? 1 : MediaPlayer.Infinite
        videoOutput: out
        audioOutput: null
        onMediaStatusChanged: {
            if (mediaStatus !== MediaPlayer.EndOfMedia)
                return;
            const next = Logic.filmEnd(root.inIntro, root.loop);
            if (next === "loop") {
                root.inIntro = false;
                play();
            } else if (next === "ended") {
                root.ended = true;
            }
        }
        onErrorOccurred: (error, errorString) => {
            console.warn("simurvan: the theme's film did not play; the still stays:", errorString);
            root.failed = true;
        }
        Component.onCompleted: if (!root.paused)
            play()
    }
    VideoOutput {
        id: out
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
    }
    // The first frame, once per film: then the connection is off, so the
    // frames after it cost no call into the script.
    Connections {
        target: out.videoSink
        enabled: !root.started
        function onVideoFrameChanged() {
            root.started = true;
        }
    }
}
