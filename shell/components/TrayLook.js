.pragma library

// How a tray icon is drawn (ADR 0374). Pure functions, tested with node
// (tests/tray_icons_test.sh).

// The icon theme name in a source Quickshell gives a tray item
// ("image://icon/<name>" or "image://icon/<name>?path=<dir>"), "" for
// any other source (a picture the app sent, a file).
function themeName(src) {
    const s = String(src || "");
    if (!s.startsWith("image://icon/"))
        return "";
    const rest = s.slice("image://icon/".length);
    const q = rest.indexOf("?");
    try {
        return decodeURIComponent(q >= 0 ? rest.slice(0, q) : rest);
    } catch (e) {
        return q >= 0 ? rest.slice(0, q) : rest;
    }
}

// True when the app named its own folder of icons beside the name
// (IconThemePath): only Quickshell can look there, so the source is kept.
function ownFolder(src) {
    return String(src || "").indexOf("?path=") >= 0;
}

// The source to draw, in order: the app's own when the theme has it (or
// it is a picture the app sent, or in its own folder); else its desktop
// entry's icon; else the theme's icon for any program. `has(name)` says
// whether the theme has a name; `entryIcon` is the desktop entry's icon
// name or "". Never a source that draws the missing-icon checkerboard.
function pick(src, has, entryIcon, path) {
    const s = String(src || "");
    const name = themeName(s);
    if (s !== "" && (name === "" || ownFolder(s) || has(name)))
        return s;
    if (entryIcon && has(entryIcon))
        return path(entryIcon);
    return path("application-x-executable");
}

// Whether an icon is drawn in one colour (a "panel" or symbolic icon:
// white or black lines meant for a bar of one shade), from its RGBA
// pixels (0..255, as a canvas gives them). Such an icon is drawn in the
// theme's text colour, so it is seen on a light bar and a dark one.
// A coloured icon (a logo, a red alert) keeps its colours.
function oneColour(data) {
    let n = 0, chroma = 0, lumMin = 1, lumMax = 0, vivid = 0;
    for (let i = 0; i + 3 < data.length; i += 4) {
        const a = data[i + 3] / 255;
        if (a < 0.35)
            continue;
        const r = data[i] / 255, g = data[i + 1] / 255, b = data[i + 2] / 255;
        const hi = Math.max(r, g, b), lo = Math.min(r, g, b);
        chroma += hi - lo;
        if (hi - lo > 0.25)
            vivid++;
        const l = 0.2126 * r + 0.7152 * g + 0.0722 * b;
        lumMin = Math.min(lumMin, l);
        lumMax = Math.max(lumMax, l);
        n++;
    }
    if (n < 4)
        return false;
    // A small coloured part (an alert badge, a dot) keeps the icon's
    // colours, however much grey is around it.
    if (vivid >= Math.max(2, n * 0.02))
        return false;
    // Grey throughout, and of one tone: no colour, no inner detail of
    // another shade (an icon in black and white keeps its drawing).
    return chroma / n < 0.08 && lumMax - lumMin < 0.35;
}
