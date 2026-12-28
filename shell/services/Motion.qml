pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland
import "MotionLogic.js" as Logic

// When the moving wallpaper moves (ADR 0354, 0355): the facts gathered in
// one place and handed to MotionLogic.decide, the same rule as the
// backend's `motion::decide`, held to one table. Each screen asks
// `decision(screen)` and only reads the answer; nothing here starts a
// program or polls (ADR 0332): the battery and the power profile come
// from Status, idleness from the compositor (ext-idle-notify), what
// covers a screen from Hyprland's own events.
//
// Settings (the `wallpaper` section, ADR 0028 layers; no menu yet):
//   "motion": "moving" | "still"        Motion: Moving or Still
//   "reduce_on_battery": true | false   on by default
Singleton {
    id: root

    // The theme's own numbers (theme.json `motion`), defaults filled in.
    readonly property var prefs: Logic.prefs(Theme.data.motion)
    readonly property var settings: Layers.wallpaper || ({})
    readonly property bool stillChosen: root.settings.motion === "still"
    readonly property bool reduceOnBattery: root.settings.reduce_on_battery !== false

    readonly property bool onBattery: Status.battery !== null && Status.battery !== undefined && !Status.plugged
    readonly property var batteryPercent: (Status.battery && typeof Status.battery.percent === "number") ? Status.battery.percent : null
    // The battery rules slow it (5 fps at a third, the intro too).
    readonly property bool slowed: root.onBattery && root.reduceOnBattery
    readonly property bool powerSaver: Status.powerProfile === "power-saver"
    // Idle from the moment hypridle dims the screen (240 s, hypridle.conf);
    // the lock and the screen off come after it.
    readonly property bool idle: idleMonitor.isIdle
    // Locked (ADR 0357): the lock's guard (bin/lock) says "locked" in
    // $XDG_RUNTIME_DIR/simurvan/lock-state from its start to its end,
    // "open" after it, each time in one rename. Read through a file watch
    // (no process, no clock), so the wallpaper stops when the session
    // locks, not only by being covered by the lock surface. Missing or
    // unreadable: not locked.
    readonly property string lockFile: (Quickshell.env("XDG_RUNTIME_DIR") || "/nonexistent") + "/simurvan/lock-state"
    property bool locked: false

    FileView {
        id: lockState
        path: root.lockFile
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: root.locked = Logic.lockedFrom(text())
        onLoadFailed: root.locked = false
    }

    IdleMonitor {
        id: idleMonitor
        timeout: 240
        respectInhibitors: true
    }

    // The facts for one screen, as the shared table names them.
    function input(screen) {
        return {
            on_battery: root.onBattery,
            battery_percent: root.batteryPercent,
            power_saver: root.powerSaver,
            reduced_motion: Theme.reducedMotion,
            still_chosen: root.stillChosen,
            covered: root.covered(screen),
            locked_or_idle: root.idle || root.locked,
            battery_full_motion: !root.reduceOnBattery
        };
    }

    // A fullscreen window on the screen's workspace, or windows over at
    // least 85 % of it (MotionLogic.covered, ADR 0363).
    function covered(screen) {
        const mon = screen ? Hyprland.monitorFor(screen) : null;
        const ws = mon ? mon.activeWorkspace : null;
        if (!ws)
            return false;
        const rects = [];
        const tops = ws.toplevels ? ws.toplevels.values : [];
        for (const t of tops) {
            const o = t.lastIpcObject || {};
            if (!o.at || !o.size || o.floating)
                continue;
            rects.push({
                x: o.at[0] - mon.x,
                y: o.at[1] - mon.y,
                w: o.size[0],
                h: o.size[1]
            });
        }
        return Logic.covered(ws.hasFullscreen, rects, screen.width, screen.height);
    }

    // Window sizes reach Quickshell on request only: asked again when a
    // window opens, closes, moves, floats or goes fullscreen (an event, not
    // a clock).
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            switch (event.name) {
            case "openwindow":
            case "closewindow":
            case "movewindow":
            case "movewindowv2":
            case "changefloatingmode":
            case "fullscreen":
            case "workspace":
            case "workspacev2":
                Hyprland.refreshToplevels();
                break;
            }
        }
    }

    function decision(screen) {
        return Logic.decide(root.prefs, root.input(screen));
    }
    function filmDecision(screen) {
        const i = root.input(screen);
        return Logic.forFilm(Logic.decide(root.prefs, i), i);
    }
}
