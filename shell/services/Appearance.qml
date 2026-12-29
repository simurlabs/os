pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "AppearanceLogic.js" as Logic

// Appearance (ADR 0195): the page's choices, read and kept by `simurvan
// appearance`. The theme, the accent and the border arrive through the
// theme file like any theme change; the shell itself reads the text size
// and the wallpaper from here. With By hour on, the backend swaps
// Porcelain and Night at the hours chosen, asked only when one is due.
Singleton {
    id: root

    property var choice: ({ theme: "sunset", by_hour: false, day_from: "07:00", night_from: "19:00",
        accent: "theme", border: 2, gaps: 6, text: "normal", edge: "hairline", wallpaper: "",
        glass: false, rounded: false })
    property string showing: "sunset"
    property var pictures: []
    property string error: ""
    property bool busy: false

    readonly property real textScale: choice.text === "small" ? 0.9 : choice.text === "large" ? 1.15 : 1
    readonly property string wallpaper: choice.wallpaper || ""
    // The menu's and panels' edge (ADR 0249): the windows' own border
    // (the accent at its width) when chosen, else the theme's hairline.
    readonly property bool edgeLikeWindows: choice.edge === "window"

    // Glass and Rounded corners (ADR 0371), two switches. Glass shows only
    // where the desktop can blur (the backend's glass_here: not where
    // every GPU draws in software); its surfaces keep the theme's colour,
    // a little see-through, the compositor blurring what is behind them.
    property bool glassHere: true
    property int cornerSize: 12
    readonly property bool glass: choice.glass === true && glassHere
    // The one radius of the windows and the shell's surfaces; 0 is square.
    readonly property int corner: choice.rounded === true ? cornerSize : 0
    // A surface's colour as Glass wears it: always over the compositor's
    // threshold (its layer rule's ignore_alpha, 0.4), so it is blurred.
    function glassy(c) {
        return root.glass ? Qt.alpha(c, Theme.dark ? 0.7 : 0.78) : c;
    }

    // A change shows at once (the page draws from `choice`) and is then kept;
    // changes made while one is being kept go out together after it.
    property var pending: ({})
    function set(change) {
        const next = Object.assign({}, root.choice, change);
        root.choice = next;
        root.pending = Object.assign({}, root.pending, change);
        root.error = "";
        if (!setter.running) flush();
    }
    function flush() {
        const p = root.pending;
        const keys = Object.keys(p);
        if (keys.length === 0) return;
        root.pending = {};
        const flag = { theme: "--theme", by_hour: "--by-hour", day_from: "--day-from", night_from: "--night-from",
            accent: "--accent", border: "--border", gaps: "--gaps", text: "--text", edge: "--edge", wallpaper: "--wallpaper",
            glass: "--glass", rounded: "--rounded" };
        const args = [];
        for (const k of keys) {
            let v = p[k];
            if (k === "by_hour" || k === "glass" || k === "rounded") v = v ? "on" : "off";
            if (k === "wallpaper" && v === "") v = "colour";
            args.push(flag[k] + "=" + v);
        }
        root.busy = true;
        setter.command = ["simurvan", "appearance", "set"].concat(args);
        setter.running = true;
    }
    function refresh() { if (!getter.running) getter.running = true; }

    Process {
        id: getter
        command: ["simurvan", "appearance", "get"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const j = JSON.parse(text);
                    if (Object.keys(root.pending).length === 0 && !setter.running) root.choice = j.choice || j;
                    root.showing = j.showing;
                    root.pictures = j.pictures || [];
                    root.glassHere = j.glass_here !== false;
                    if (j.corner > 0) root.cornerSize = j.corner;
                } catch (e) {}
            }
        }
    }
    Process {
        id: setter
        stderr: StdioCollector { id: setterErr }
        onExited: code => {
            root.busy = false;
            if (code !== 0) root.error = setterErr.text.replace(/^error: /, "").trim() || "Could not change the appearance";
            Theme.reread();
            if (Object.keys(root.pending).length > 0) root.flush();
            else root.refresh();
        }
    }
    // A change made elsewhere (another screen's menu, the CLI) shows too:
    // the file is watched, not polled.
    FileView {
        path: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/simurvan/appearance.json"
        watchChanges: true
        printErrors: false
        onFileChanged: root.refresh()
    }
    Process { id: ticker; command: ["simurvan", "appearance", "tick"]; onExited: root.refresh() }
    // Each minute the shell itself works out which theme is due (no
    // process) and holds it against the theme applied, the one the theme
    // file says (ADR 0332): the backend is asked only when they differ, so
    // at the hour the theme changes, and once at the start when the shell
    // was not running across that hour. A swap that did not take (a tick
    // that failed, a theme file not changed) is asked again after 2 min,
    // then twice as long each time up to an hour, never every minute.
    property string askedFor: ""
    property real retryAt: 0
    property real retryMs: 0
    function byHour() {
        if (root.choice.by_hour !== true || !Theme.ready)
            return;
        const d = new Date();
        const now = d.getHours() * 60 + d.getMinutes();
        const applied = Theme.data.name || "";
        const want = Logic.themeAt(root.choice, now);
        if (want === applied) {
            root.askedFor = "";
            root.retryAt = 0;
            root.retryMs = 0;
        } else if (Logic.tickDue(root.choice, applied, now, root.askedFor, d.getTime(), root.retryAt) && !ticker.running) {
            root.retryMs = want === root.askedFor ? Logic.retryWait(root.retryMs) : Logic.retryWait(0);
            root.retryAt = d.getTime() + root.retryMs;
            root.askedFor = want;
            ticker.running = true;
        }
    }
    Timer {
        interval: 60000
        repeat: true
        running: root.choice.by_hour === true && Theme.ready
        triggeredOnStart: true
        onTriggered: root.byHour()
    }
}
