pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The touchpad and mouse (ADR 0205): read when the menu's Keyboard opens
// (ADR 0227), changed through `simurvan pointer set`, which checks, applies
// at once and keeps the choice. Speed waits until the steps stop, like DNS
// (ADR 0197).
Singleton {
    id: root
    property bool loaded: false
    property bool touchpad: false
    property bool touchpadEnabled: true // the touchpad itself on or off
    property bool naturalScroll: true
    property bool tapToClick: true
    property bool disableWhileTyping: true
    property bool mouseNaturalScroll: false
    property int speed: 0              // -10..10
    property string error: ""
    property bool busy: false
    // The change that just landed, for the panel to say on its row.
    signal done(string what)

    function refresh() {
        if (!getter.running)
            getter.running = true;
    }
    function set(flag, value, what) {
        root.error = "";
        root.busy = true;
        setter.what = what;
        setter.command = ["simurvan", "pointer", "set", "--" + flag + "=" + value];
        setter.running = true;
    }
    function setTouchpad(on) {
        root.touchpadEnabled = on;
        set("touchpad", on ? "on" : "off", "touchpad");
    }
    function setNatural(on) {
        root.naturalScroll = on;
        set("natural-scroll", on ? "on" : "off", "natural");
    }
    function setTap(on) {
        root.tapToClick = on;
        set("tap-to-click", on ? "on" : "off", "tap");
    }
    function setWhileTyping(on) {
        root.disableWhileTyping = on;
        set("disable-while-typing", on ? "on" : "off", "typing");
    }
    function setMouseNatural(on) {
        root.mouseNaturalScroll = on;
        set("mouse-natural-scroll", on ? "on" : "off", "mouse");
    }
    function setSpeed(v) {
        root.speed = Math.max(-10, Math.min(10, v));
        speedLater.restart();
    }
    Timer {
        id: speedLater
        interval: 400
        onTriggered: root.set("speed", String(root.speed), "speed")
    }

    Process {
        id: getter
        command: ["simurvan", "pointer", "get"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const j = JSON.parse(text);
                    root.touchpad = j.touchpad;
                    root.touchpadEnabled = j.touchpad_enabled !== false;
                    root.naturalScroll = j.natural_scroll;
                    root.tapToClick = j.tap_to_click;
                    root.disableWhileTyping = j.disable_while_typing;
                    root.mouseNaturalScroll = j.mouse_natural_scroll;
                    root.speed = j.speed;
                    root.loaded = true;
                } catch (e) {}
            }
        }
    }
    Process {
        id: setter
        property string what: ""
        stderr: StdioCollector {
            id: setterErr
        }
        onExited: code => {
            root.busy = false;
            if (code !== 0)
                root.error = setterErr.text.replace(/^error: /, "").trim() || "Could not change the pointer";
            else
                root.done(setter.what);
            root.refresh();
        }
    }
}
