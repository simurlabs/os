pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The Themes room's themes (ADR 0251): the list `simurvan theme list
// --json` gives, in the room's order, and trying one on. A theme is tried
// on by rendering its shell colours (`simurvan theme render quickshell`)
// once, kept for the room's next visit, and handed to Theme, which the
// whole shell draws from; Esc puts the theme in use back, Enter keeps the
// one tried through `simurvan appearance`, like every other choice.
Singleton {
    id: root

    property var list: []
    // Each theme's shell colours, rendered once, by name.
    property var worn: ({})
    // The theme to show next: a key held down skips the ones between.
    property string wanted: ""

    function load() {
        if (!lister.running)
            lister.running = true;
    }
    function indexOf(name) {
        for (let i = 0; i < root.list.length; i++)
            if (root.list[i].name === name)
                return i;
        return -1;
    }

    function tryOn(name) {
        root.wanted = name;
        const d = root.worn[name];
        if (d) {
            root.wear(d);
            return;
        }
        if (!renderer.running)
            root.render(name);
    }
    // The window border chosen in Appearance rides along, so a panel
    // edged like windows keeps its width while themes are tried.
    function wear(d) {
        const now = Theme.worn || Theme.data;
        const shape = Object.assign({}, d.shape || {});
        if (now.shape && now.shape.window_border !== undefined)
            shape.window_border = now.shape.window_border;
        Theme.tryOn(Object.assign({}, d, {
            shape: shape
        }));
    }
    function render(name) {
        renderer.name = name;
        renderer.command = ["simurvan", "theme", "render", "quickshell", "--theme", name];
        renderer.running = true;
    }
    function putBack() {
        root.wanted = "";
        Theme.putBack();
    }
    // Enter on the theme already in use puts it back as it is, with its
    // chosen accent, never the tried copy in the theme's own.
    function keep(name) {
        root.wanted = "";
        // Nothing tried: nothing changes (By hour stays on).
        if (!Theme.trying || (name === Appearance.choice.theme && !Appearance.choice.by_hour)) {
            Theme.putBack();
            return;
        }
        Theme.keepWearing();
        Appearance.set({
            theme: name,
            by_hour: false
        });
    }
    // An accent chosen while a theme is tried is chosen for that theme:
    // both are kept, and the theme file brings them in together.
    // With nothing tried it is only an accent: the theme and By hour stay.
    function chooseAccent(name, accent) {
        if (!Theme.trying) {
            Appearance.set({
                accent: accent
            });
            return;
        }
        root.wanted = "";
        Theme.keepWearing();
        Appearance.set({
            theme: name,
            by_hour: false,
            accent: accent
        });
    }
    // By hour picks the theme by the clock: the trying ends first.
    function toggleByHour() {
        root.putBack();
        Appearance.set({
            by_hour: !Appearance.choice.by_hour
        });
    }

    Process {
        id: lister
        command: ["simurvan", "theme", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const l = JSON.parse(text);
                    if (Array.isArray(l) && l.length > 0)
                        root.list = l;
                } catch (e) {
                    console.warn("simurvan: themes: the list is not valid JSON:", e);
                }
            }
        }
    }
    Process {
        id: renderer
        property string name: ""
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    const w = Object.assign({}, root.worn);
                    w[renderer.name] = d;
                    root.worn = w;
                    if (renderer.name === root.wanted)
                        root.wear(d);
                } catch (e) {}
            }
        }
        onExited: {
            if (root.wanted !== "" && !root.worn[root.wanted] && root.wanted !== renderer.name)
                root.render(root.wanted);
        }
    }
}
