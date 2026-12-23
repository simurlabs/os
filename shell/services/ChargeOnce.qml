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

    readonly property var dev: UPower.displayDevice
    readonly property var pack: UPower.devices.values.find(d => d.isLaptopBattery) ?? null
    readonly property string packPath: pack && pack.nativePath !== "" ? "/org/freedesktop/UPower/devices/battery_" + pack.nativePath : ""
    readonly property bool over: active && dev !== null && dev.ready
        && Battery.onceDone(dev.state === UPowerDeviceState.FullyCharged ? 4 : 0, Math.round(dev.percentage * 100))
    onOverChanged: if (over) choose("limit")

    FileView {
        id: mark
        path: root.file
        printErrors: false
        onLoaded: root.active = true
        onLoadFailed: root.active = false
    }

    // One step at a time: the threshold through UPower, then the mark.
    property string want: ""
    Process {
        id: threshold
        command: []
        onExited: code => {
            if (code !== 0) {
                root.busy = false;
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
            root.busy = false;
            if (code === 0) root.active = root.want === "once";
            root.done(code === 0, root.want);
        }
    }
    // mode: "limit", "once" or "full".
    function choose(mode) {
        if (root.busy || root.packPath === "" || ["limit", "once", "full"].indexOf(mode) < 0) return false;
        root.busy = true;
        root.want = mode;
        threshold.command = ["busctl", "--system", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "EnableChargeThreshold", "b", mode === "limit" ? "true" : "false"];
        threshold.running = true;
        return true;
    }
}
