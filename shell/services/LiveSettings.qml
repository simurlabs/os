pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Services.Pipewire
import "MenuText.js" as MenuText
import "Battery.js" as Battery

// ADR 0306: the settings a menu result can be, read from and written to
// the live services the bar and the panels already hold: Status (from
// `simurvan status --watch`), Pipewire, Bluetooth and Toggles. Nothing is
// started to read a value, so a result row and its keys cost nothing.
// `what` is MenuText.controlOf(id).what.
Singleton {
    id: root

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var adapter: Bluetooth.defaultAdapter
    PwObjectTracker {
        objects: root.sink ? [root.sink] : []
    }
    // The power modes this machine has, as the Battery panel offers them:
    // no Performance where the profile daemon has none.
    readonly property var profiles: Battery.modeOptions(Status.hasPerformance)
    readonly property var profileIds: profiles.map(p => p.id)

    // A slider's value, 0..1, or null when the system does not say.
    function level(what) {
        if (what === "brightness")
            return Status.brightness === null || Status.brightness === undefined ? null : Status.brightness / 100;
        if (what === "volume")
            return root.sink && root.sink.audio ? root.sink.audio.volume : null;
        return null;
    }
    function muted(what) {
        return what === "volume" && root.sink !== null && root.sink.audio !== null && root.sink.audio.muted;
    }
    // A switch's state.
    function on(what) {
        switch (what) {
        case "wifi":
            return Status.wifi !== null && Status.wifi !== undefined && Status.wifi.enabled === true;
        case "bluetooth":
            return root.adapter !== null && root.adapter.enabled;
        case "dnd":
            return Status.dnd;
        case "night":
            return Status.nightLight;
        case "awake":
            return Toggles.keepAwake;
        case "mic":
            return Toggles.micMuted;
        // ADR 0371: Appearance's switches, as its page shows them.
        case "glass":
            return Appearance.glass;
        case "rounded":
            return Appearance.choice.rounded === true;
        }
        return false;
    }
    // A choice's value: the power mode, or null with no power profiles.
    function chosen(what) {
        return what === "profile" ? Status.powerProfile : null;
    }
    // Whether this machine has the setting at all: no row offers a
    // control it cannot move (MenuText.controlAvailable).
    function has(c) {
        if (!c)
            return false;
        return MenuText.controlAvailable(c, {
            level: c.kind === "slider" ? level(c.what) : null,
            chosen: c.kind === "choice" ? chosen(c.what) : null,
            wifi: Status.wifi,
            adapter: root.adapter,
            mic: Toggles.hasMic,
            glass: Appearance.glassHere
        });
    }

    function setLevel(what, v) {
        const c = Math.max(0, Math.min(1, v));
        if (what === "brightness")
            Status.setBrightness(Math.max(MenuText.controlOf("panel:display").min, Math.round(c * 100)));
        else if (what === "volume" && root.sink && root.sink.audio) {
            // A muted output is heard again when its volume is moved, as on
            // the Sound tile.
            root.sink.audio.muted = false;
            root.sink.audio.volume = c;
        }
    }
    function toggleMute(what) {
        if (what === "volume" && root.sink && root.sink.audio)
            root.sink.audio.muted = !root.sink.audio.muted;
    }
    function choose(what, id) {
        if (what === "profile" && root.profileIds.indexOf(id) >= 0)
            Status.setProfile(id);
    }
    function flip(what) {
        switch (what) {
        case "wifi":
            Status.setWifi(!on("wifi"));
            break;
        case "bluetooth":
            if (root.adapter)
                root.adapter.enabled = !root.adapter.enabled;
            break;
        case "dnd":
            Status.setDnd(!Status.dnd);
            break;
        case "night":
            Status.setNightLight(!Status.nightLight);
            break;
        case "awake":
            Toggles.toggleKeepAwake();
            break;
        case "mic":
            Toggles.toggleMic();
            break;
        case "glass":
        case "rounded":
            setOn(what, !on(what));
            break;
        }
    }
    // ADR 0311: what this machine has, for MenuText.command: the controls
    // it can move and the power modes it offers. Read when a command is
    // typed, never on a frame.
    function facts() {
        const ids = ["panel:display", "panel:sound", "panel:wifi", "panel:bluetooth", "toggle:dnd", "toggle:night", "toggle:awake", "toggle:mic", "toggle:glass", "toggle:rounded", "shell:powermode"];
        return {
            has: ids.filter(id => has(MenuText.controlOf(id))),
            modes: root.profiles.map(p => ({
                        id: p.id,
                        label: p.label
                    }))
        };
    }
    // The setting a command moves, as it is now (MenuText.commandNow).
    function now(cmd) {
        if (!cmd)
            return null;
        const c = cmd.control;
        const m = root.profiles.find(p => p.id === chosen(c.what));
        return {
            level: c.kind === "slider" ? level(c.what) : null,
            muted: muted(c.what),
            on: c.kind === "toggle" ? on(c.what) : false,
            mode: m ? m.label : ""
        };
    }
    // ADR 0311: a switch as the system says it is, or null before its
    // first read (Do not disturb), so a command never acts on a guess.
    function state(what) {
        if (what === "dnd")
            return Status.dnd === null || Status.dnd === undefined ? null : Status.dnd === true;
        return on(what);
    }
    // A switch set to `value` by its own setter, never by flipping it.
    function setOn(what, value) {
        switch (what) {
        case "wifi":
            Status.setWifi(value);
            break;
        case "bluetooth":
            if (root.adapter)
                root.adapter.enabled = value;
            break;
        case "dnd":
            Status.setDnd(value);
            break;
        case "night":
            Status.setNightLight(value);
            break;
        case "awake":
            if (Toggles.keepAwake !== value)
                Toggles.toggleKeepAwake();
            break;
        case "mic":
            if (Toggles.micMuted !== value)
                Toggles.toggleMic();
            break;
        case "glass":
            if (Appearance.glassHere && Appearance.glass !== value)
                Appearance.set({ glass: value });
            break;
        case "rounded":
            if ((Appearance.choice.rounded === true) !== value)
                Appearance.set({ rounded: value });
            break;
        }
    }
    // ADR 0311: a command, done. A switch is set to what was said, never
    // flipped blind: "wifi off" with Wi-Fi off changes nothing.
    function apply(cmd) {
        if (!cmd || !has(cmd.control))
            return;
        const c = cmd.control, op = cmd.op;
        if (op.level !== undefined || op.by !== undefined) {
            const to = MenuText.commandLevel(cmd, level(c.what));
            if (to !== null)
                setLevel(c.what, to);
        } else if (op.mute !== undefined) {
            if (c.what === "volume" && root.sink && root.sink.audio && root.sink.audio.muted !== op.mute)
                root.sink.audio.muted = op.mute;
        } else if (op.on !== undefined) {
            const to = MenuText.commandWrite(op, state(c.what));
            if (to !== null)
                setOn(c.what, to);
        } else if (op.mode !== undefined)
            choose(c.what, op.mode);
    }
    // One step from the row's keys (MenuText.controlStep says to where).
    function step(c, dir) {
        if (!c || !has(c))
            return;
        if (c.kind === "slider") {
            const to = MenuText.controlStep(c, level(c.what), dir);
            if (to !== null)
                setLevel(c.what, to);
        } else if (c.kind === "choice") {
            const to = MenuText.controlStep(c, chosen(c.what), dir, root.profileIds);
            if (to !== null)
                choose(c.what, to);
        }
    }
}
