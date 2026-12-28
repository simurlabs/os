import QtQuick
import QtMultimedia

// A theme's film (ADR 0355): its intro once, then its loop over and over,
// muted, filling the screen. Hardware decoding where the platform has
// it (QtMultimedia's FFmpeg backend picks VA-API or another). Paused
// when the wallpaper is frozen; a film that fails says so and is hidden.
Item {
    id: root
    property string intro: ""
    property string loop: ""
    property bool paused: false
    // Playing (or paused on a frame it has drawn), never failed.
    readonly property bool playing: !failed && started
    property bool failed: false
    property bool started: false
    property bool inIntro: root.intro !== ""

    onIntroChanged: {
        root.inIntro = root.intro !== "";
        player.play();
    }
    onLoopChanged: {
        if (!root.inIntro)
            player.play();
    }
    onPausedChanged: root.paused ? player.pause() : player.play()

    MediaPlayer {
        id: player
        source: root.inIntro ? "file://" + root.intro : (root.loop !== "" ? "file://" + root.loop : "")
        loops: root.inIntro ? 1 : MediaPlayer.Infinite
        videoOutput: out
        audioOutput: null
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.EndOfMedia && root.inIntro && root.loop !== "") {
                root.inIntro = false;
                play();
            }
        }
        onPlaybackStateChanged: if (playbackState === MediaPlayer.PlayingState)
            root.started = true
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
}
