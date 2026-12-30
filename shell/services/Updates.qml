pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "UpdateLogic.js" as Fmt

// Updates and earlier systems (ADR 0210). `simurvan update --dry-run
// --json` lists the upgrades without root; updating, listing the earlier
// systems and rolling back need root, so they run through pkexec and the
// polkit agent asks for the password. Nothing here writes a file: the CLI
// takes its snapshots, checks the result and undoes a broken update.
Singleton {
    id: root

    property var packages: []          // [{ name, from, to, added, dropped, size }]
    property var also: []              // [{ name, size }]: what comes along (ADR 0338)
    property real download: 0          // bytes the update downloads, 0 when unknown
    property bool checking: false
    // A channel update asked for while a check runs (ADR 0374): started
    // the moment the check ends, never dropped. "" when none waits.
    property string queuedChannel: ""
    property bool queued: false
    property bool checked: false
    property date checkedAt: new Date(0)
    property string error: ""

    property bool updating: false
    property string progress: ""       // the last line the update printed
    property bool restart: false       // a new kernel or an earlier system waits for a restart
    // ADR 0338: what the update is doing, from its `simurvan-progress` lines.
    // step: "", "sync", "download", "snapshot", "install", "check".
    property string step: ""
    property real stepDone: 0          // bytes downloaded, or packages installed
    property real stepTotal: 0
    property string stepPackage: ""    // the package installed last
    // ADR 0369: the download's speed (bytes a second), pacman's phase in
    // the install (verify, install, hooks), and the package moving most.
    property real speed: 0
    property string phase: ""
    property string moving: ""
    // ADR 0369: an update started outside the shell holds the lock:
    // its pid, read from its owner record and /proc by files, never a
    // program (ADR 0312). A record a killed update left reads 0.
    property int elsewherePid: 0
    readonly property bool elsewhere: elsewherePid > 0 && !updating
    // Why the new system needs a restart (`kernel`, `microcode`,
    // `graphics`, or "" for none), kept until the restart: a later update
    // that needs none leaves it. `restartLater` once "Later" was chosen.
    property string rebootWhy: ""
    // What the run under way said in its own done line (review on #397):
    // reset when each run starts, so an old run's answer never acts again.
    property string runReboot: ""
    property bool runShell: false
    // The run said its done line: its changes are kept (an update without
    // snapshots that ends with problems keeps them too); an undone or
    // stopped run says none.
    property bool runDone: false
    // The update's own window, in the middle of the screen in use (ADR
    // 0338): opened by Update now, it shows what will change and how big
    // it is, then the update as it runs. `installed`: the packages done so
    // far, each ticked off in its list.
    property bool windowOpen: false
    property var installed: ({})
    // The download, a package at a time (ADR 0338): the packages in the
    // order pacman takes them, with their sizes, and the bytes each has.
    property var queue: []
    property var got: ({})
    // ADR 0369: the packages the install pass under way installs (a retry
    // leaves out what it holds back); [] when not known.
    property var targets: []
    property bool finished: false      // the last update ended while the window was open
    function openWindow() {
        root.finished = false;
        root.windowOpen = true;
        if (!root.checked && !root.checking)
            root.check();
    }
    // What a check found while a finished update's window was open,
    // shown once it closes.
    property var pending: null
    function closeWindow() {
        root.windowOpen = false;
        if (root.finished && root.pending !== null) {
            root.packages = root.pending.packages || [];
            root.also = root.pending.also || [];
            root.download = root.pending.download || 0;
        } else if (root.finished) {
            root.packages = [];
            root.also = [];
            root.download = 0;
        }
        // The finished run's marks go with its list; a run still under way
        // keeps them when only its window is hidden.
        if (root.finished)
            root.clearMarks();
        root.pending = null;
        root.finished = false;
    }
    property bool restartLater: false

    property var snapshots: []         // [{ number, date, kind, pre, description }], newest first
    property bool snapshotsLoaded: false
    property bool loadingSnapshots: false
    property int rollingBack: -1

    signal done(string what)           // "updated", "uptodate", "rolledback"

    // The earlier systems a person rolls back to: the system before each
    // update, and the one as installed.
    readonly property var earlier: snapshots.filter(s => s.kind === "before" || s.description === "Simurvan as installed")

    function check() {
        if (checking || updating)
            return;
        root.quiet = false;
        root.error = "";
        root.checking = true;
        checker.running = true;
    }

    // Checked on its own (ADR 0218): two minutes after the desktop starts,
    // then every six hours, only while the network reaches the internet
    // (`simurvan system online`: NetworkManager says it does). Nothing is downloaded or installed: the
    // check reads a copy of the package lists, without root. A check on its
    // own that fails says nothing; the bar's cell shows only when updates
    // wait.
    property bool quiet: false
    function checkQuietly() {
        if (checking || updating || online.running)
            return;
        online.running = true;
    }
    Timer {
        interval: 2 * 60 * 1000
        running: true
        onTriggered: root.checkQuietly()
    }
    Timer {
        interval: 6 * 60 * 60 * 1000
        running: true
        repeat: true
        onTriggered: root.checkQuietly()
    }
    Process {
        id: online
        command: ["simurvan", "system", "online"]
        onExited: code => {
            if (code !== 0 || root.checking || root.updating)
                return;
            root.quiet = true;
            root.checking = true;
            checker.running = true;
        }
    }
    // ADR 0374: `channel` set, the machine follows that channel first, in
    // the same run (one password): the menu's Switch and update.
    function update(channel) {
        if (updating)
            return;
        if (checking) {
            root.queuedChannel = channel || "";
            root.queued = true;
            return;
        }
        root.queued = false;
        root.queuedChannel = "";
        updater.command = ["pkexec", "simurvan", "update", "-y", "--progress"].concat(channel ? ["--channel", channel] : []);
        root.error = "";
        root.progress = "";
        root.step = "";
        root.stepDone = 0;
        root.stepTotal = 0;
        root.stepPackage = "";
        root.speed = 0;
        root.phase = "";
        root.moving = "";
        root.clearMarks();
        root.runReboot = "";
        root.runShell = false;
        root.runDone = false;
        root.finished = false;
        root.updating = true;
        updater.running = true;
    }
    // ADR 0338: the restart a new kernel, microcode or graphics driver
    // waits for, now or later.
    function restartNow() {
        Quickshell.execDetached(["systemctl", "reboot"]);
    }
    function later() {
        root.restartLater = true;
    }
    // A run's package marks: the queue, the bytes each has, the ticks.
    function clearMarks() {
        root.targets = [];
        root.installed = {};
        root.queue = [];
        root.got = {};
    }
    // One progress line (`simurvan-progress {json}`) read into the step;
    // false when the line is not one.
    function readProgress(line) {
        const p = Fmt.progressOf(line);
        if (p === null)
            return false;
        if (p.step === "done") {
            root.runReboot = p.reboot || "";
            root.runShell = p.shell === true;
            root.runDone = true;
            return true;
        }
        if (p.step === "queue") {
            root.queue = p.packages || [];
            return true;
        }
        if (p.step === "targets") {
            root.targets = p.packages || [];
            return true;
        }
        if (p.step === "download")
            root.speed = p.speed || 0;
        if (p.step === "install")
            root.phase = p.phase || "";
        if (p.files) {
            root.moving = Fmt.movingMost(root.got, p.files) || root.moving;
            const got = Object.assign({}, root.got);
            for (const n in p.files)
                got[n] = p.files[n];
            root.got = got;
        }
        // Each install pass opens with a line naming no package (a retry
        // after an undo too, review on #397): its ticks start afresh.
        if (p.step === "install" && !p.package)
            root.installed = {};
        // A package the state facts install while the update checks is
        // ticked; the step stays the check.
        if (!(p.step === "install" && p.package && root.step === "check")) {
            root.step = p.step;
            root.stepDone = p.done || 0;
            root.stepTotal = p.total || 0;
        }
        if (p.package) {
            root.stepPackage = p.package;
            if (p.step === "install") {
                const done = Object.assign({}, root.installed);
                done[p.package] = true;
                root.installed = done;
            }
        }
        return true;
    }
    function loadSnapshots() {
        if (loadingSnapshots)
            return;
        root.error = "";
        root.loadingSnapshots = true;
        lister.running = true;
    }
    function rollback(n) {
        if (rollingBack >= 0 || updating)
            return;
        root.error = "";
        root.rollingBack = n;
        roller.command = ["pkexec", "simurvan", "rollback", String(n)];
        roller.running = true;
    }
    // The last line of what a command said on stderr, for one line of error.
    function lastLine(t, fallback) {
        const lines = t.trim().split("\n").filter(l => l.trim() !== "");
        const l = lines.length > 0 ? lines[lines.length - 1].replace(/^error:\s*/, "") : "";
        return l !== "" ? l : fallback;
    }

    Process {
        id: checker
        command: ["simurvan", "update", "--dry-run", "--json"]
        stdout: StdioCollector {
            id: checkOut
        }
        stderr: StdioCollector {
            id: checkErr
        }
        onExited: code => {
            root.checking = false;
            if (root.queued) {
                // The update asked for during the check goes first; it
                // reads the databases afresh itself.
                root.update(root.queuedChannel);
                return;
            }
            if (code !== 0) {
                if (!root.quiet) {
                    root.checkedAt = new Date();
                    root.error = root.lastLine(checkErr.text, "Could not check for updates");
                }
                return;
            }
            root.checkedAt = new Date();
            try {
                const got = JSON.parse(checkOut.text);
                // A finished update's window keeps showing what it did.
                if (root.finished && root.windowOpen) {
                    root.checked = true;
                    root.pending = got;
                    return;
                }
                root.packages = got.packages || [];
                root.also = got.also || [];
                root.download = got.download || 0;
                root.checked = true;
            } catch (e) {
                root.error = "Could not read the list of updates";
            }
        }
    }
    Process {
        id: updater
        stdout: SplitParser {
            onRead: line => {
                if (!root.readProgress(line) && line.trim() !== "")
                    root.progress = line.trim();
            }
        }
        stderr: StdioCollector {
            id: updErr
        }
        onExited: code => {
            root.updating = false;
            Channel.refresh();
            // pkexec: 126 the password was not given, 127 not allowed.
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0 && code !== 4) {
                root.error = root.lastLine(updErr.text, "The update stopped; nothing was changed");
                // Undone or stopped (no done line): nothing it ticked is
                // installed (review on #397). Kept with problems: the ticks
                // stay, they are what changed.
                if (!root.runDone)
                    root.clearMarks();
                return;
            }
            // ADR 0338: a restart only when the update says one is needed.
            if (root.runReboot !== "") {
                root.rebootWhy = root.runReboot;
                root.restart = true;
                root.restartLater = false;
            }
            root.step = "";
            // The window keeps the list it showed, every package ticked,
            // until it is closed; the panel's list empties.
            root.finished = root.windowOpen;
            if (!root.windowOpen) {
                root.packages = [];
                root.also = [];
                root.download = 0;
            }
            root.done("updated");
            root.check();
            // The shell starts again on its new files through its stale
            // mark (ADR 0351), the same way after an update run anywhere.
            staleCheck.restart();
        }
    }
    Timer {
        id: shellAgain
        interval: 1500
        // Never under a check, an update or a roll back still running (the
        // shell owns their results): it waits for them, and goes only when
        // no restart has come to wait meanwhile.
        onTriggered: {
            if (root.updating || root.checking || root.rollingBack >= 0)
                shellAgain.restart();
            else if (!root.restart)
                Quickshell.execDetached(["/usr/share/simurvan/bin/shell-after-update"]);
        }
    }
    // ADR 0351: the marks the post-transaction hook leaves in this
    // session's runtime dir, after an update run from this panel, a shell
    // or pacman itself. The shell's own files, Quickshell or Qt changed:
    // it starts again once (shell-after-update waits for pacman and takes
    // the mark, so one restart however many ask). Hyprland's binary was
    // replaced: the running one keeps its config and asks, calmly, for a
    // restart; nothing logs out by itself.
    // The desktop's marks are its own Hyprland's (its instance dir): a new
    // Hyprland in the same login never inherits them.
    readonly property string runDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
    readonly property string hyprDir: {
        const sig = Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") || "";
        return root.runDir === "" || sig === "" || sig.indexOf("/") >= 0 ? "" : root.runDir + "/hypr/" + sig;
    }
    FileView {
        id: shellStale
        path: root.runDir === "" ? "" : root.runDir + "/simurvan-shell-stale"
        printErrors: false
        onLoaded: shellAgain.restart()
    }
    // Still paused once pacman is done (the transaction failed before its
    // post hook, or the desktop did not answer it): read the config again.
    FileView {
        id: desktopPaused
        path: root.hyprDir === "" ? "" : root.hyprDir + "/simurvan-paused"
        printErrors: false
        onLoaded: {
            if (!resumeDesktop.running)
                resumeDesktop.running = true;
        }
    }
    Process {
        id: resumeDesktop
        command: ["/usr/share/simurvan/bin/shell-after-update", "--resume"]
    }
    FileView {
        id: desktopStale
        path: root.hyprDir === "" ? "" : root.hyprDir + "/simurvan-desktop-stale"
        printErrors: false
        onLoaded: {
            if (root.rebootWhy === "") {
                root.rebootWhy = "desktop";
                root.restart = true;
                root.restartLater = false;
            }
        }
    }
    // ADR 0369: who holds the update lock, read while the window shows.
    FileView {
        id: ownerFile
        path: "/run/simurvan/update-owner"
        printErrors: false
        onLoaded: ownerStat.reload()
        onLoadFailed: root.elsewherePid = 0
    }
    FileView {
        id: ownerStat
        readonly property var pid: (ownerFile.text().match(/^pid=(\d+)\s*$/m) || [])[1]
        path: pid ? "/proc/" + pid + "/stat" : ""
        printErrors: false
        onLoaded: root.elsewherePid = Fmt.ownerRunning(ownerFile.text(), ownerStat.text())
        onLoadFailed: root.elsewherePid = 0
    }
    function readOwner() {
        ownerFile.reload();
    }
    // A reopened window never shows the last reading: not running until
    // the record is read again (CodeRabbit on #428).
    onWindowOpenChanged: if (windowOpen) {
        root.elsewherePid = 0;
        root.readOwner();
    }
    Timer {
        id: staleCheck
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (!shellAgain.running && !root.updating) {
                shellStale.reload();
                desktopStale.reload();
                desktopPaused.reload();
            }
            if (root.windowOpen && !root.updating)
                root.readOwner();
        }
    }
    Process {
        id: lister
        command: ["pkexec", "simurvan", "rollback", "--list", "--json"]
        stdout: StdioCollector {
            id: listOut
        }
        stderr: StdioCollector {
            id: listErr
        }
        onExited: code => {
            root.loadingSnapshots = false;
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0) {
                root.error = root.lastLine(listErr.text, "Could not read the earlier systems");
                return;
            }
            try {
                root.snapshots = (JSON.parse(listOut.text) || []).slice().reverse();
                root.snapshotsLoaded = true;
            } catch (e) {
                root.error = "Could not read the earlier systems";
            }
        }
    }
    Process {
        id: roller
        command: []
        stderr: StdioCollector {
            id: rollErr
        }
        onExited: code => {
            root.rollingBack = -1;
            if (code === 126 || code === 127) {
                root.error = "Not allowed: the password was not given";
                return;
            }
            if (code !== 0) {
                root.error = root.lastLine(rollErr.text, "Could not roll back; nothing was changed");
                return;
            }
            root.restart = true;
            root.done("rolledback");
        }
    }
}
