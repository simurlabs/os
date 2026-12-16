pragma Singleton

import QtQuick
import Quickshell

// A focus session timer (SUPER+M). The bar shows it while it runs.
Singleton {
    id: root

    property int minutes: 25
    property bool running: false
    property real endsAt: 0
    property int left: 0              // seconds

    readonly property real progress: running ? 1 - left / (minutes * 60) : 0
    readonly property string label: Math.floor(left / 60) + ":" + String(left % 60).padStart(2, "0")

    function toggle() {
        if (running) stop(); else start();
    }
    function start() {
        root.endsAt = Date.now() + minutes * 60 * 1000;
        root.left = minutes * 60;
        root.running = true;
    }
    function stop() {
        root.running = false;
        root.left = 0;
    }

    Timer {
        interval: 1000
        repeat: true
        running: root.running
        onTriggered: {
            root.left = Math.max(0, Math.round((root.endsAt - Date.now()) / 1000));
            if (root.left === 0) {
                root.running = false;
                Quickshell.execDetached(["notify-send", "-a", "Simurvan", "Focus session done", root.minutes + " minutes. Take a break."]);
            }
        }
    }
}
