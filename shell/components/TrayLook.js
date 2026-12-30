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

// Whether the pixels read are Quickshell's missing-icon checkerboard
// (magenta and black squares): what its icon provider gives when neither
// the theme nor the app's own folder has the name. The picture loads like
// any other, so only its pixels tell: magenta and black in about equal
// parts, laid as squares, so the colour changes along most rows AND most
// columns (bands of the two colours change along one way only). `w` and
// `h` are the picture's width and height in pixels.
function checkerboard(data, w, h) {
    if (!(w > 0 && h > 0) || data.length < w * h * 4)
        return false;
    const kind = new Array(w * h);
    let n = 0, magenta = 0, black = 0;
    for (let p = 0; p < w * h; p++) {
        const i = p * 4;
        const r = data[i], g = data[i + 1], b = data[i + 2];
        kind[p] = data[i + 3] < 200 ? 0 : r > 150 && b > 150 && g < 100 ? 1 : r < 50 && g < 50 && b < 50 ? 2 : 3;
        if (kind[p] !== 0)
            n++;
        if (kind[p] === 1)
            magenta++;
        else if (kind[p] === 2)
            black++;
    }
    if (n < 16 || magenta < n * 0.2 || black < n * 0.2 || magenta + black < n * 0.6)
        return false;
    // Whether a line changes from magenta to black (or back), passing
    // over the blended pixels a scaled picture has where squares meet.
    const flips = (at, n, step) => {
        let last = 0;
        for (let k = 0; k < n; k++) {
            const c = kind[at + k * step];
            if (c !== 1 && c !== 2)
                continue;
            if (last !== 0 && c !== last)
                return true;
            last = c;
        }
        return false;
    };
    let rows = 0, cols = 0;
    for (let y = 0; y < h; y++)
        if (flips(y * w, w, 1))
            rows++;
    for (let x = 0; x < w; x++)
        if (flips(x, h, w))
            cols++;
    return rows >= h * 0.5 && cols >= w * 0.5;
}

// Where a picture of iw x ih goes in a box of w x h, kept to its shape
// and centred (as the icon itself is drawn): [x, y, width, height].
function fitIn(iw, ih, w, h) {
    if (!(iw > 0 && ih > 0))
        return [0, 0, w, h];
    const k = Math.min(w / iw, h / ih);
    const dw = iw * k, dh = ih * k;
    return [(w - dw) / 2, (h - dh) / 2, dw, dh];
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
