.pragma library

// The login screen's palette and layout (ADR 0072). Its colours are the
// boot screen's, Zafaran night, not a theme's: the login screen carries on
// from the boot screen (ADR 0040, 0070) with the same night, the same
// Simurgh and the same saffron, whatever theme the desktop wears.
// tests/greeter_test.sh holds each value to its other copies
// (simurvan.script, make-boot-art.py, greeter/hyprland.lua,
// check_handoff.py), and tests/shell_logic_test.sh runs these functions.

var night = "#1A1D24";      // the boot screen, the console's colour 0
var saffron = "#D9B66C";    // the Simurgh, the hairline, the dots
var gilt = "#F0D79C";       // saffron's light: a password shown, the held bird
var parchment = "#B4AFA5";  // the few words PAM says
var ember = "#D98364";      // a wrong password: the hairline, never a shake

// The Simurgh's image (art/simurgh.png, make-boot-art.py), in pixels.
var birdW = 747;
var birdH = 719;

// The password field (ADR 0179): a calm row of dots over a quiet saffron
// hairline, well clear of the bird. One dot for each character, as every
// login screen people know draws them, up to as many as the
// line holds; nothing else moves or glints. The line is lineAlpha of
// saffron, still: never a breath, never a light running along it.
var lineAlpha = 0.6;
// Tab: the dots become the password in gilt in this long (ms); hiding it
// again is at once (audit LOGIN-TAB: never on the screen a moment more).
var revealMs = 120;

// The light of the hour (ADR 0082): while the login screen waits, the
// Simurgh's light is the hour's, by the machine's own local clock, the same
// hours in every region. A change of light only, nothing added: the bird and
// its halo in another colour, the halo at another strength. Saman's palette
// (2026-12-10): a colour for the bird, one for its halo and the halo's
// strength (`glow`). Day is the boot screen's saffron bird as it is; night's
// bird is #CC8758 at 0.88 over the night, baked so the bird stays opaque.
// make-boot-art.py draws art/simurgh-HOUR.svg and art/halo-HOUR.png in these.
var hours = {
    dawn: { bird: "#F1D69C", halo: "#EFC98A", glow: 0.52 },
    day: { bird: "#D9B66C", halo: "#D9B66C", glow: 0.62 },
    dusk: { bird: "#E0995A", halo: "#E28A48", glow: 0.68 },
    night: { bird: "#B77A52", halo: "#C2623A", glow: 0.50 }
};
// The order the lights are drawn in: day (the saffron bird) beneath.
var hourNames = ["day", "dawn", "dusk", "night"];
// The boot screen's light: the saffron bird, its halo at 0.6. The login
// screen's first frame is this (ADR 0076); a held bird lets the hour go.
var bootGlow = 0.6;
// How long the light takes to move to a new hour's (ms): slower than the
// bird's breath (4 s), so it is not seen to move.
var lightMs = 8000;
// The hour's keys, in minutes of the local day: between two keys the light
// blends smoothly from one to the other.
var hourKeys = [
    [0, "night"], [270, "night"], [330, "dawn"], [420, "dawn"], [510, "day"],
    [990, "day"], [1050, "dusk"], [1140, "dusk"], [1230, "night"], [1440, "night"]
];

// A light: the weight of each hour (summing to 1) and the halo's strength.
function mixLight(w) {
    const out = { glow: 0 };
    for (const n of hourNames) {
        out[n] = w[n] || 0;
        out.glow += out[n] * hours[n].glow;
    }
    return out;
}

// The boot screen's light (no hour): the saffron bird at the boot's glow.
function bootLight() {
    return { day: 1, dawn: 0, dusk: 0, night: 0, glow: bootGlow };
}

// The minute of the local day of a Date (the machine's clock and zone).
function minuteOf(date) {
    return date.getHours() * 60 + date.getMinutes() + date.getSeconds() / 60;
}

// The light at `minute` of the local day (0 to 1440).
function hourLight(minute) {
    const m = ((Number(minute) % 1440) + 1440) % 1440;
    for (let i = 1; i < hourKeys.length; i++) {
        const a = hourKeys[i - 1], b = hourKeys[i];
        if (m > b[0])
            continue;
        const w = {};
        if (a[1] === b[1]) {
            w[a[1]] = 1;
        } else {
            const t = (m - a[0]) / (b[0] - a[0]);
            const k = t * t * (3 - 2 * t);
            w[a[1]] = 1 - k;
            w[b[1]] = k;
        }
        return mixLight(w);
    }
    return mixLight({ night: 1 });
}

// The opacity of each hour's bird drawn over the saffron one (dawn, dusk,
// night in that order), so the stack is the light's mix exactly: light k at
// its weight over the sum of the weights up to it.
function birdLayers(l) {
    let sum = l.day;
    const out = [];
    for (const n of ["dawn", "dusk", "night"]) {
        sum += l[n];
        out.push(sum > 0 ? Math.min(1, l[n] / sum) : 0);
    }
    return out;
}

// The halos are drawn each at its weight; two half-strength halos over each
// other are weaker than one (1 - (1 - a/2)^2 < a). The group is raised by
// this, at a halo's typical alpha, so a mix is as strong as either alone
// (1 for a single light).
var haloRef = 0.3;
function haloGain(l) {
    let rest = 1;
    for (const n of hourNames)
        rest *= 1 - l[n] * haloRef;
    return haloRef / (1 - rest);
}

// Where everything is on a screen of width x height (in the units the
// caller draws in), exactly as simurvan.script places the bird and its
// passphrase field: the bird a third of the height, never wider than half
// the width, a little above the middle; under it, past a clear gap of more
// than a third of the bird's height (ADR 0179), the row of dots and the
// hairline under them, nothing else. `icon` is the size the few words under
// the field are set from. Every size follows the bird's, so a screen of any
// size or scale is the same picture.
function layout(width, height) {
    const s = Math.min(height * 0.34 / birdH, width * 0.5 / birdW);
    const w = Math.max(1, Math.floor(birdW * s)), h = Math.max(1, Math.floor(birdH * s));
    const x = Math.floor(width / 2 - w / 2), y = Math.floor(height / 2 - h / 2 - height * 0.03);
    const icon = Math.floor(Math.max(14, w * 0.055));
    const gap = Math.floor(w * 0.05);
    // The dots: their size, the step from one centre to the next, the row's
    // centre line, and how many the line holds.
    const dot = Math.max(6, Math.round(w * 0.026));
    const dotStep = Math.round(dot * 2);
    const dotY = y + h + Math.round(h * 0.36);
    const lineW = Math.round(w * 0.66);
    return {
        scale: s,
        x: x,
        y: y,
        width: w,
        height: h,
        dot: dot,
        dotStep: dotStep,
        dotY: dotY,
        dotsMax: Math.floor((lineW - dot) / dotStep) + 1,
        lineY: dotY + Math.round(dot * 1.9),
        // One length, typed or not: the field never grows with the password.
        lineRest: lineW,
        lineMax: lineW,
        icon: icon,
        gap: gap
    };
}

// The x of each dot's left edge for `count` characters on a screen
// `width` wide: a row centred on the screen, never more than the line holds.
function dots(l, width, count) {
    const n = Math.max(0, Math.min(l.dotsMax, Math.floor(count)));
    const left = Math.round(width / 2 - ((n - 1) * l.dotStep + l.dot) / 2);
    const out = [];
    for (let i = 0; i < n; i++)
        out.push(left + i * l.dotStep);
    return out;
}

// What a key says of Caps Lock: true (on) or false (off) when it typed a
// letter, by whether the letter came out in capitals against Shift; null
// when it typed no letter and so says nothing.
function capsFrom(text, shift) {
    const ch = String(text || "");
    if (ch.length !== 1 || ch.toUpperCase() === ch.toLowerCase())
        return null;
    return (ch === ch.toUpperCase()) !== !!shift;
}

// The keyboard of the login screen's Hyprland (`hyprctl devices -j`,
// `json`): its layout's name, whether Caps Lock is on (null when Hyprland
// did not say), and the layout it started with (`base`, kept by the
// caller: the machine's first, ADR 0078). `other` is the layout's name
// when it is not that one, else "".
function keyboard(json, base) {
    let kbs = [];
    try {
        kbs = (JSON.parse(String(json || "")) || {}).keyboards || [];
    } catch (e) {
        kbs = [];
    }
    const kb = kbs.find(k => k && k.main) || kbs[0];
    if (!kb || typeof kb.active_keymap !== "string" || kb.active_keymap === "")
        return { base: base || "", other: "", caps: null };
    const first = base || kb.active_keymap;
    return { base: first, other: kb.active_keymap !== first ? kb.active_keymap : "", caps: typeof kb.capsLock === "boolean" ? kb.capsLock : null };
}

// The tiny hint under the line (ADR 0081), only when there is something to
// heed: Caps Lock on, or another layout than the machine's first.
function hint(caps, other) {
    return [caps ? "Caps Lock" : "", String(other || "")].filter(w => w !== "").join(" \u00b7 ");
}

// The words a failed login shows under the field, in parchment: what PAM
// said (a locked account, the text login a second prompt needs), or
// "Wrong password". The ember line says it too, but never alone: colour is
// not seen by everyone (audit UI-6, ADR 0135); since ADR 0179 nothing
// shakes.
function failureWords(text) {
    return String(text || "").trim();
}

// ADR 0358: the theme's accent on the login screen. The record root writes
// (/var/lib/simurvan/greeter-accent/accent.json, `simurvan theme
// greeter-accent`, crates/simurvan-theme/src/greeter_accent.rs) is one
// fixed line of two colours, already held to its contrast guard there; it
// is taken here only in exactly that form. Anything else (no file, another
// form, another version) is today's saffron and gilt, untinted, so the
// login screen draws exactly as before.
var accentRecord = /^\{"version":1,"accent":"(#[0-9A-F]{6})","light":"(#[0-9A-F]{6})"\}\n?$/;
function tint(text) {
    const s = typeof text === "string" && text.length <= 128 ? text : "";
    const m = accentRecord.exec(s);
    if (!m || (m[1] === saffron && m[2] === gilt))
        return { tinted: false, accent: saffron, light: gilt };
    return { tinted: true, accent: m[1], light: m[2] };
}

// The Simurgh in another colour, still a vector: its SVG (one fill, `from`)
// with that fill set to `to`, as a data: URL Qt's SVG reader draws at the
// size asked (sourceSize), so the bird is as sharp at every scale as the
// shipped file. "" when the SVG has no such fill or `to` is not #RRGGBB.
function recolour(svg, from, to) {
    const hex = /^#[0-9A-Fa-f]{6}$/;
    const text = String(svg || "");
    const fill = 'fill="' + from + '"';
    if (!hex.test(String(to)) || text.indexOf(fill) < 0)
        return "";
    return "data:image/svg+xml;base64," + Qt.btoa(text.split(fill).join('fill="' + to + '"'));
}
