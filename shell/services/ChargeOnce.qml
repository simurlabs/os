pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import "Battery.js" as Battery

// The charge limit's three ways (ADR 0278), and the one that needs a
// watcher: "100% once" turns the battery's threshold off and leaves a mark
// in the state folder; the next time the battery is full
// (Battery.onceDone) the threshold goes back on and the mark goes. The
// mark outlives the shell and a restart, so the limit always comes back.
// Every change goes through UPower (EnableChargeThreshold, polkit), never
// /sys. Reacts to UPower's own signals; nothing polls.
Singleton {
    id: root
    readonly property string file: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/simurvan/charge-once"
    property bool active: false
    property bool busy: false
    // ok, the mode asked for
    signal done(bool ok, string mode)

    readonly property var pack: UPower.devices.values.find(d => d.isLaptopBattery) ?? null
    readonly property string packPath: pack && pack.nativePath !== "" ? "/org/freedesktop/UPower/devices/battery_" + pack.nativePath : ""
    // Full is read on the battery whose threshold changed, not the
    // combined display device: with a second battery still at its limit,
    // the combined charge might never reach full.
    readonly property bool over: active && pack !== null && pack.ready
        && Battery.onceDone(pack.state === UPowerDeviceState.FullyCharged ? 4 : 0, Math.round(pack.percentage * 100))
    // The restore runs as soon as it can: when the battery fills, and also
    // when the battery's path or a running change is what held it back
    // (a full battery at the shell's start). A restore UPower refused is
    // not retried in a loop; the next mark or start tries again.
    property bool gaveUp: false
    readonly property bool restoreDue: over && packPath !== "" && !busy && !gaveUp
    onRestoreDueChanged: if (restoreDue) choose("limit", true)
    onActiveChanged: gaveUp = false

    FileView {
        id: mark
        path: root.file
        printErrors: false
        onLoaded: root.active = true
        onLoadFailed: root.active = false
    }

    // One step at a time: the threshold through UPower, then the mark.
    property string want: ""
    property bool auto: false
    Process {
        id: threshold
        command: []
        onExited: code => {
            if (code !== 0) {
                root.busy = false;
                if (root.auto) root.gaveUp = true;
                root.done(false, root.want);
                return;
            }
            markProc.command = root.want === "once"
                ? ["sh", "-c", 'mkdir -p -- "${1%/*}" && : > "$1"', "sh", root.file]
                : ["rm", "-f", "--", root.file];
            markProc.running = true;
        }
    }
    Process {
        id: markProc
        command: []
        onExited: code => {
            if (code === 0) {
                root.busy = false;
                root.active = root.want === "once";
                root.done(true, root.want);
            } else if (root.want === "once") {
                // No mark, nothing would put the limit back: undo the
                // threshold, so a refused "once" never means charging
                // to 100 % for good.
                undo.running = true;
            } else {
                // The limit or always 100 % took, but the mark stayed:
                // it is still there. A restore that could not remove it
                // stops here, before busy clears, so it does not run again.
                if (root.auto) root.gaveUp = true;
                root.busy = false;
                root.done(false, root.want);
            }
        }
    }
    Process {
        id: undo
        command: ["busctl", "--system", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "EnableChargeThreshold", "b", "true"]
        onExited: {
            root.busy = false;
            root.done(false, "once");
        }
    }
    // mode: "limit", "once" or "full"; auto for the watcher's own restore.
    function choose(mode, auto) {
        if (root.busy || root.packPath === "" || ["limit", "once", "full"].indexOf(mode) < 0) return false;
        root.busy = true;
        root.want = mode;
        root.auto = auto === true;
        threshold.command = ["busctl", "--system", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "EnableChargeThreshold", "b", mode === "limit" ? "true" : "false"];
        threshold.running = true;
        return true;
    }
}
