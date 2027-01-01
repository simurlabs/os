import QtQuick
import QtQuick.Window
import Quickshell

// tests/menu_perf_test.sh only (SIMURVAN_PERF=1; ADR 0245, 0246): says
// "simurvan-<name>: drawn <ms since the epoch>" once, when the window it
// is in has put its first frame at full size on the screen after `armed`
// turned on, so a test can read it against the time it asked. Takes no
// room, draws nothing, and does nothing at all without SIMURVAN_PERF.
Item {
    id: root
    property string name: ""
    property bool armed: false
    readonly property bool on: Quickshell.env("SIMURVAN_PERF") === "1"
    property bool waiting: false
    width: 0
    height: 0
    onArmedChanged: waiting = armed && on
    // A window made already open (ADR 0410) arms its probe from the
    // start, which no change announces.
    Component.onCompleted: waiting = armed && on
    Connections {
        target: root.waiting ? root.Window.window : null
        ignoreUnknownSignals: true
        function onFrameSwapped() {
            const w = root.Window.window;
            if (!root.waiting || !w || w.width < 2)
                return;
            root.waiting = false;
            console.info("simurvan-" + root.name + ": drawn " + Date.now());
        }
    }
}
