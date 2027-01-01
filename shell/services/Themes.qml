pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "ThemesLogic.js" as Logic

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
    // Each is { d: the colours, stamp: its card's stamp when rendered }
    // (ThemesLogic.js): kept only while the theme is made from the same.
    property var worn: ({})
    property string wornLook: ""
    function look() {
        const c = Appearance.choice;
        return [c.accent, c.glass, c.rounded, c.border].join("|");
    }
    // The theme to show next: a key held down skips the ones between.
    property string wanted: ""

    // The list is followed, not asked for (ADR 0398, 0418): `theme list
    // --json --watch` writes it once, then again each time a theme folder
    // comes, goes, is renamed or changes in any themes root (one's own,
    // ~/.config/simurvan/themes/, and the installed themes',
    // /usr/share/simurvan/themes/), so a theme dropped in or installed is
    // here at once, with nothing to run. It is the one list: nothing here
    // looks for themes itself. Opening the room only makes sure the
    // watcher is up.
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
        const r = root.worn[name];
        if (r) {
            root.wear(r.d);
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
        renderer.stamp = Logic.stampOf(root.list, name);
        renderer.stale = false;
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

    // One list, as the watcher writes it: a render is dropped when its
    // theme is now made from something else than it was rendered from
    // (its card's stamp: a file, a folder, its motion or shader speed,
    // `theme.strict`), or the name is gone, and rendered again when tried
    // next (ADR 0252, 0354; Greptile on #484). A theme that did not change
    // keeps its render, so a theme copied in never costs the others one.
    // A theme being tried that is gone ends the trying first (Logic.lost).
    function take(text) {
        try {
            const l = JSON.parse(text);
            if (!Array.isArray(l) || l.length === 0)
                return;
            const k = Logic.kept(root.worn, l);
            if (k.dropped)
                root.worn = k.worn;
            if (Logic.lost(l, root.wanted))
                root.putBack();
            root.list = l;
        } catch (e) {
            console.warn("simurvan: themes: the list is not valid JSON:", e);
        }
    }

    Process {
        id: lister
        command: ["simurvan", "theme", "list", "--json", "--watch"]
        running: true
        stdout: SplitParser {
            onRead: line => root.take(line)
        }
        onExited: again.start()
    }
    // Started again after 2 s, then twice as long after each stop, up to
    // 5 minutes: a home with no themes folder that can be made must not
    // start it every 2 s forever. A list read is proof it runs.
    property int wait: 2000
    onListChanged: root.wait = 2000
    Timer {
        id: again
        interval: root.wait
        onTriggered: {
            lister.running = true;
            root.wait = Math.min(root.wait * 2, 300000);
        }
    }
    Process {
        id: renderer
        property string name: ""
        property string look: ""
        // The theme's stamp when its render started, and whether the
        // render was dropped for the theme changing meanwhile.
        property var stamp: undefined
        property bool stale: false
        stdout: StdioCollector {
            onStreamFinished: {
                // Rendered for choices since changed: not kept, rendered
                // again when tried next.
                if (renderer.look !== root.wornLook)
                    return;
                // The theme changed while it was rendered (Greptile on
                // #486): its old colours are not kept; rendered again.
                if (!Logic.current(root.list, renderer.name, renderer.stamp)) {
                    renderer.stale = true;
                    return;
                }
                try {
                    const d = JSON.parse(text);
                    const w = Object.assign({}, root.worn);
                    w[renderer.name] = {
                        d: d,
                        stamp: renderer.stamp
                    };
                    root.worn = w;
                    if (renderer.name === root.wanted)
                        root.wear(d);
                } catch (e) {}
            }
        }
        onExited: {
            if (Logic.again(root.list, root.wanted, root.worn, renderer.name, renderer.stale))
                root.render(root.wanted);
        }
    }
}
