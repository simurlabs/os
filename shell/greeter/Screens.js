.pragma library

// Which screen the login screen and the desktop's cover are drawn on (ADR
// 0160). Plain functions over Quickshell's screens (name, x, y), so
// tests/shell_logic_test.sh runs them without Quickshell.

// A laptop's own panel, by its connector (a screen's name): the three
// hypr/lid.lua and `simurvan`'s is_internal name.
function internal(name) {
    return /^(eDP|LVDS|DSI)/.test(String(name || ""));
}

// The screen the Simurgh, the field and the keyboard are on, and the
// desktop's cover after it: another screen than the laptop's own panel
// when one is on (a docked laptop, its lid often closed), then the one at
// the top left of the layout, whatever order the screens are listed in.
function primary(screens) {
    var best = null;
    for (var i = 0; i < screens.length; i++) {
        var s = screens[i];
        if (best === null) {
            best = s;
        } else if (internal(s.name) !== internal(best.name)) {
            if (!internal(s.name))
                best = s;
        } else if (s.x < best.x || (s.x === best.x && s.y < best.y)) {
            best = s;
        }
    }
    return best;
}
