pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "ScreenLight.js" as ScreenLight

// The writes of external screens' brightness (ADR 0317), paced by
// ScreenLight.plan. Here and not in the Display page, which is unloaded
// when its panel closes (Greptile on #374): a value let go just before
// the panel closes is still written.
//
// `move(name, percent)` asks for a level; `takesRead(name)` says whether
// a level read now may be shown. `refused(name)`: a write the screen did
// not take. `settled(name)`: nothing for that screen waits or runs any
// more, so it may be read again.
Singleton {
    id: root

    property var plan: ScreenLight.fresh()
    signal refused(string name)
    signal settled(string name)

    function move(name, percent) {
        step({
            t: "move",
            name: name,
            percent: percent
        });
    }
    function takesRead(name) {
        return ScreenLight.takesRead(root.plan, name);
    }
    function step(ev) {
        ev.now = Date.now();
        const r = ScreenLight.plan(root.plan, ev);
        root.plan = r.st;
        if (r.start) {
            writer.target = r.start;
            writer.command = ["simurvan", "monitors", "brightness", r.start.name, String(r.start.percent)];
            writer.running = true;
        } else if (r.wait > 0) {
            tick.interval = r.wait;
            tick.restart();
        }
    }

    Process {
        id: writer
        property var target: null
        onExited: c => {
            const name = target ? target.name : "";
            if (c !== 0 && name !== "")
                root.refused(name);
            root.step({
                t: "done"
            });
            if (name !== "" && root.takesRead(name))
                root.settled(name);
        }
    }
    Timer {
        id: tick
        repeat: false
        onTriggered: root.step({
            t: "tick"
        })
    }
}
