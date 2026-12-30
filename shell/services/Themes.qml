pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The Themes room's themes (ADR 0251): the list `simurvan theme list
// --json` gives, in the room's order, and trying one on. A theme is tried
// on by rendering its shell colours with the Appearance choices on it
// (`simurvan theme render quickshell --chosen`) once, kept for the room's
// next visit, and handed to Theme, which the whole shell draws from; Esc puts the theme in use back, Enter keeps the
// one tried through `simurvan appearance`, like every other choice.
Singleton {
    id: root

    property var list: []
    // Each theme's shell colours, rendered once, by name, with the
    // Appearance choices they were rendered with (`look`): a change of
    // accent, Glass, corners or border renders them again (Greptile on
    // #465), so a theme tried on shows the colours it will be kept in.
    property var worn: ({})
    property string wornLook: ""
    function look() {
        const c = Appearance.choice;
        return [c.accent, c.glass, c.rounded, c.border].join("|");
    }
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
        if (root.wornLook !== root.look()) {
            root.worn = ({});
            root.wornLook = root.look();
        }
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
        // Rounded corners (ADR 0371) are the user's, not the theme's: a
        // theme tried on keeps the corners the applied file carries (its
        // dressed radii), so the preview is the look that will be kept.
        if (Appearance.choice.rounded === true && now.shape)
            for (const k of ["radius_window", "radius_control", "window_rounding"])
                if (now.shape[k] !== undefined)
                    shape[k] = now.shape[k];
        Theme.tryOn(Object.assign({}, d, {
            shape: shape
        }));
    }
    function render(name) {
        renderer.name = name;
        renderer.look = root.look();
        renderer.command = ["simurvan", "theme", "render", "quickshell", "--theme", name, "--chosen"];
        renderer.running = true;
    }
    function putBack() {
        root.wanted = "";
        Theme.putBack();
    }
    // A theme was picked on this visit: worn already, or still being
    // rendered (a key pressed before its colours came).
    readonly property bool picked: wanted !== "" || Theme.trying
    // Enter keeps the theme picked. Nothing picked, or the theme already
    // in use: it is put back as it is, with its chosen accent (By hour
    // stays on), never the tried copy in the theme's own.
    function keep(name) {
        const picked = root.picked;
        root.wanted = "";
        if (!picked || (name === Appearance.choice.theme && !Appearance.choice.by_hour)) {
            Theme.putBack();
            return;
        }
        Theme.keepWearing();
        Appearance.set({
            theme: name,
            by_hour: false
        });
    }
    // An accent chosen while a theme is picked is chosen for that theme:
    // both are kept, and the theme file brings them in together. With
    // nothing picked it is only an accent: the theme and By hour stay.
    function chooseAccent(name, accent) {
        const picked = root.picked;
        root.wanted = "";
        if (!picked) {
            Appearance.set({
                accent: accent
            });
            return;
        }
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
                    if (Array.isArray(l) && l.length > 0) {
                        // A person's own theme may have changed since it
                        // was last tried (ADR 0252), and a name stands for
                        // one's own theme or the built-in behind it
                        // (ADR 0354): a render is dropped when the theme
                        // under its name was or is one's own, or the name
                        // is gone, and rendered again when tried next.
                        const w = Object.assign({}, root.worn);
                        const was = {};
                        for (const t of root.list) was[t.name] = t.own === true;
                        let stale = false;
                        for (const t of l) {
                            if ((t.own || was[t.name]) && w[t.name] !== undefined) {
                                delete w[t.name];
                                stale = true;
                            }
                        }
                        for (const n of Object.keys(w)) {
                            if (!l.some(t => t.name === n)) {
                                delete w[n];
                                stale = true;
                            }
                        }
                        if (stale)
                            root.worn = w;
                        root.list = l;
                    }
                } catch (e) {
                    console.warn("simurvan: themes: the list is not valid JSON:", e);
                }
            }
        }
    }
    Process {
        id: renderer
        property string name: ""
        property string look: ""
        stdout: StdioCollector {
            onStreamFinished: {
                // Rendered for choices since changed: not kept, rendered
                // again when tried next.
                if (renderer.look !== root.wornLook)
                    return;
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
