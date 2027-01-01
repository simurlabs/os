import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
import "../services/MotionLogic.js" as Logic

// The moving wallpaper (ADR 0355), over the theme's colour and picture,
// which stay under it as the still: a shader of Simurvan's own, built to
// .qsb at package time, or a film of the theme's own. It is drawn only
// when Motion says so for this screen, at its frames a second (a Timer
// writes the time, so the shell never draws at the monitor's rate; the
// loop at the theme's own, the intro at 15 at least, ADR 0363) and its
// share of the resolution (layer.textureSize), and it comes in with
// the theme's intro on login and on a theme switch. Once it covers the
// screen the picture under it is not drawn (ADR 0363): each frame then
// costs the shader's own pixels and one pass to the screen. Anything that fails
// (no .qsb, no GPU path, no QtMultimedia, a film that does not play)
// hides it: the colour and the picture under it are the fallback.
Item {
    id: root
    required property var screen
    // The picture shown under it (films are matched to its stem). The
    // theme's own film or shader plays over the theme's own picture alone;
    // a picture chosen or tried is left still, never covered (ADR 0414).
    property string picture: ""
    readonly property var bg: Theme.data.background || ({})
    readonly property string kind: Logic.kind(root.bg, root.picture, Theme.wallpaper)
    readonly property var films: Logic.films(root.bg, root.picture, Theme.wallpaper)

    readonly property var decision: root.kind === "video" ? Motion.filmDecision(root.screen) : Motion.decision(root.screen)
    readonly property bool moving: root.decision.mode === "moving"
    readonly property bool still: root.decision.mode === "still"
    // Seen: what is drawn here, either moving or its still frame.
    readonly property bool drawn: (shaderLoader.ready || filmLoader.ready) && root.kind !== "still"
    // Opaque over the whole screen, faded in: the picture and the colour
    // under it need not be drawn (Wallpaper.qml, ADR 0363).
    readonly property bool covering: root.drawn && root.opacity === 1
    visible: root.drawn
    opacity: root.drawn ? 1 : 0
    Behavior on opacity {
        NumberAnimation {
            duration: Theme.reducedMotion ? 0 : 420
            easing.type: Easing.OutCubic
        }
    }

    // One of Simurvan's shaders with the theme's colours; the live layer
    // and the still's own shot are each one.
    component Look: ShaderEffect {
        property size res
        property real time
        property real intro
        readonly property real period: root.period
        readonly property vector4d params: root.paramVec
        readonly property color base: Theme.base
        readonly property color deep: Qt.darker(Theme.base, Theme.dark ? 1.45 : 1.06)
        readonly property color accent: Theme.accent
        readonly property color accent2: Theme.turquoise
        readonly property color glow: Theme.warning
        readonly property color ember: Theme.danger
        fragmentShader: Qt.resolvedUrl("../shaders/" + root.bg.shader + ".frag.qsb")
        onStatusChanged: if (status === ShaderEffect.Error)
            console.warn("simurvan: moving wallpaper", root.bg.shader, "did not load; the still stays:", log)
    }

    // ---- The shader --------------------------------------------------
    readonly property real period: root.bg.period > 0 ? root.bg.period : 48
    // Style "none" has no intro (review on #415).
    readonly property real introSeconds: Logic.introSeconds(root.bg)
    readonly property real stillAt: root.bg.still_at >= 0 ? root.bg.still_at : 6
    readonly property var params: root.bg.params || ({})
    readonly property real speed: root.params.speed > 0 ? root.params.speed : 1
    // The shader's own two parameters, in the order theme.json declares them.
    readonly property vector4d paramVec: {
        const p = root.params;
        const s = root.bg.shader;
        if (s === "lajvard-night")
            return Qt.vector4d(root.speed, p.density ?? 1, p.nebula ?? 0.34, 0);
        if (s === "chini-tiles")
            return Qt.vector4d(root.speed, p.sheen ?? 0.5, p.breathe ?? 0.5, 0);
        return Qt.vector4d(root.speed, p.ribbons ?? 4, p.glow ?? 0.5, 0);
    }
    readonly property real drawScale: root.moving ? root.decision.scale : (Motion.prefs.scale || 0.5)

    property real time: 0
    property real introElapsed: 0
    property real lastTick: 0
    readonly property bool introDone: root.introElapsed >= root.introSeconds

    // The intro, from the start, on login and whenever the theme changes.
    function restart() {
        root.time = 0;
        root.introElapsed = 0;
        root.lastTick = Date.now();
        root.stilled();
    }
    // Still, frozen or stopped: the still frame at still_at (still), or
    // the frame it has (frozen, stopped: nothing new is drawn).
    function stilled() {
        if (root.still) {
            root.time = root.stillAt;
            root.introElapsed = root.introSeconds;
        }
    }
    readonly property string themeName: Theme.data.name || ""
    onThemeNameChanged: restart()
    onStillChanged: stilled()
    Component.onCompleted: {
        root.restart();
        root.writeReport();
    }

    Timer {
        id: pacing
        interval: Math.round(1000 / Logic.paceFps(root.decision.fps, root.introDone, Motion.slowed))
        repeat: true
        running: root.visible && root.moving && root.kind === "shader" && shaderLoader.ready
        onRunningChanged: root.lastTick = Date.now()
        onTriggered: {
            const now = Date.now();
            const dt = (now - root.lastTick) / 1000;
            root.lastTick = now;
            if (!root.introDone)
                root.introElapsed += Math.min(dt, 0.25);
            root.time = Logic.advance(root.time, dt, root.speed, root.period, root.introDone, Logic.paceFps(root.decision.fps, root.introDone, Motion.slowed));
        }
    }

    // Drawn into a layer at a share of the screen, upscaled smoothly: the
    // art is soft, so half the size costs a quarter and looks the same.
    // At the screen's own size there is no layer: it would only add a
    // pass (ADR 0363). The shader then draws straight into the window.
    Item {
        id: canvas
        anchors.fill: parent
        layer.enabled: root.kind === "shader" && shaderLoader.ready && Logic.useLayer(root.drawScale)
        layer.smooth: true
        layer.textureSize: Qt.size(Math.max(1, Math.round(root.width * root.drawScale)), Math.max(1, Math.round(root.height * root.drawScale)))

        Loader {
            id: shaderLoader
            anchors.fill: parent
            active: root.kind === "shader"
            asynchronous: true
            readonly property bool ready: status === Loader.Ready && item !== null && item.status === ShaderEffect.Compiled
            sourceComponent: Look {
                res: canvas.layer.enabled ? canvas.layer.textureSize : Qt.size(canvas.width, canvas.height)
                time: root.time
                intro: Logic.introAt(root.introElapsed, root.introSeconds)
            }
        }
    }

    // ---- The film ----------------------------------------------------
    // QtMultimedia is loaded only for a theme with a film, through a
    // Loader: when it is missing, only this fails, never the shell.
    Loader {
        id: filmLoader
        anchors.fill: parent
        active: root.kind === "video" && root.films !== null && !root.still && root.decision.mode !== "stopped"
        asynchronous: true
        readonly property bool ready: status === Loader.Ready && item !== null && item.playing
        source: active ? "MovingFilm.qml" : ""
        onLoaded: {
            item.intro = Qt.binding(() => root.films ? root.films.intro : "");
            item.loop = Qt.binding(() => root.films ? root.films.loop : "");
            item.paused = Qt.binding(() => root.decision.mode !== "moving");
        }
        onStatusChanged: if (status === Loader.Error)
            console.warn("simurvan: QtMultimedia is not there; the theme's film shows its still")
    }

    // ---- The still for the lock screen and the login ------------------
    // The shader's own frame at still_at, drawn by a shader of its own at
    // the screen's full size (never by moving the live one, review on
    // #415), grabbed once per theme and size to
    // ~/.cache/simurvan/still/<theme>-<W>x<H>.png. Under the live layer,
    // which is opaque, and loaded only until the file is saved.
    readonly property string stillDir: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) + "/simurvan/still"
    readonly property string stillFile: Logic.stillFile(root.stillDir, root.themeName, root.width, root.height)
    property string grabbed: ""
    property bool grabbing: false
    // Tries for this file; a cache that cannot be written gives up after
    // Logic.STILL_TRIES, so the full-size shot never stays under the live
    // layer, drawn again with every frame (ADR 0363).
    property int grabTries: 0
    onStillFileChanged: root.grabTries = 0
    readonly property bool shooting: shaderLoader.ready && root.themeName !== "" && root.width > 0 && root.grabbed !== root.stillFile && (root.grabbing || root.grabTries < Logic.STILL_TRIES)
    // Makes the folder (FileView makes the path it writes).
    FileView {
        id: keep
        path: root.stillDir + "/.keep"
        printErrors: false
    }
    Loader {
        id: stillShot
        z: -1
        anchors.fill: parent
        active: root.shooting
        sourceComponent: Look {
            res: Qt.size(root.width, root.height)
            time: root.stillAt
            intro: 1
        }
    }
    function grabStill() {
        const shot = stillShot.item;
        if (root.grabbing || !shot || shot.status !== ShaderEffect.Compiled)
            return;
        const file = root.stillFile;
        // Grabbing first: the shot stays loaded through this try's grab,
        // the fifth's too (CodeRabbit on #421).
        root.grabbing = true;
        root.grabTries += 1;
        keep.setText("");
        const asked = shot.grabToImage(r => {
            root.grabbing = false;
            if (r.saveToFile(file))
                root.grabbed = file;
        });
        if (!asked)
            root.grabbing = false;
    }
    Timer {
        interval: 700
        repeat: true // until saved
        running: root.shooting
        onTriggered: root.grabStill()
    }

    // ---- What it is doing, for tools/motion-bench.sh (ADR 0363) ---------
    // One small file per screen in the runtime folder, rewritten only when
    // something in it changes (an event, never a clock): whether the Timer
    // ticks, and every fact that decides it, so the bench knows it measured
    // what it set and can say why not.
    readonly property string runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string screenName: (root.screen && root.screen.name) ? String(root.screen.name).replace(/[^A-Za-z0-9._-]/g, "_") : ""
    readonly property string report: {
        const i = Motion.input(root.screen);
        return JSON.stringify({
            screen: root.screenName,
            kind: root.kind,
            mode: root.decision.mode,
            fps: Logic.paceFps(root.decision.fps, root.introDone, Motion.slowed),
            ticking: root.kind === "shader" ? pacing.running : (root.kind === "video" && filmLoader.ready && root.visible && root.decision.mode === "moving"),
            layer: canvas.layer.enabled,
            drawn: root.drawn && root.visible,
            chosen: Motion.stillChosen ? "still" : "moving",
            covered: i.covered,
            on_battery: i.on_battery,
            power_saver: i.power_saver,
            reduced_motion: i.reduced_motion,
            locked_or_idle: i.locked_or_idle
        });
    }
    // Written at once (a few bytes on the runtime tmpfs), so the last one,
    // "gone" when the screen's wallpaper goes, is not left to an event loop
    // that may end first (Greptile on #421).
    FileView {
        id: reporter
        path: root.runtimeDir !== "" && root.screenName !== "" ? root.runtimeDir + "/simurvan/motion/" + root.screenName + ".json" : ""
        printErrors: false
        blockWrites: true
    }
    property bool gone: false
    function writeReport() {
        if (reporter.path !== "" && !root.gone)
            reporter.setText(root.report + "\n");
    }
    function writeGone() {
        root.gone = true;
        if (reporter.path !== "")
            reporter.setText(JSON.stringify({ screen: root.screenName, mode: "gone", ticking: false }) + "\n");
    }
    onReportChanged: root.writeReport()
    Component.onDestruction: root.writeGone()
}
