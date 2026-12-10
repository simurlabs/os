.pragma library

// The login screen's palette and layout (ADR 0072). Its colours are the
// boot screen's, Zafaran night, not a theme's: the login screen carries on
// from the boot screen (ADR 0040, 0070) with the same night, the same
// Simurgh and the same saffron, whatever theme the desktop wears.
// tests/greeter_test.sh holds each value to its other copies
// (simurvan.script, make-boot-art.py, greeter/hyprland.lua,
// check_handoff.py), and tests/shell_logic_test.sh runs these functions.

var night = "#1A1D24";      // the boot screen, the console's colour 0
var saffron = "#D9B66C";    // the Simurgh, the hairline, the feathers
var gilt = "#F0D79C";       // saffron's light: the glint, a password shown
var parchment = "#B4AFA5";  // the few words PAM says
var ember = "#D98364";      // a wrong password: the hairline, never a shake

// The Simurgh's image (art/simurgh.png, make-boot-art.py), in pixels.
var birdW = 747;
var birdH = 719;

// The wing over the hairline (ADR 0081): always `wing` feathers fanned
// along a curve that rises to its tips, as the Simurgh's wings do. A
// password lights `wingLit` of them, whatever its length, in a pattern that
// turns at every key, so how long it is cannot be read off the screen. The
// pattern: feather i is lit when (i * wingStride + turn) mod wing is under
// wingLit, and each key moves the turn on by wingTurn (wingStride and
// wingTurn share no factor with wing, so every turn is another pattern and
// each key relights a few feathers, never all of them).
var wing = 13;
var wingLit = 7;
var wingStride = 5;
var wingTurn = 3;
// A feather not lit: the wing is there, quietly, even with nothing typed.
var wingRest = 0.16;
// How far the outermost feathers lean out from upright, in degrees.
var wingSpread = 32;
// The lean drawn into the feather's own image (make-boot-art.py, feather):
// taken off, so the middle feather stands upright.
var featherLean = 14;
// Tab: the feathers become the password in gilt in this long (ms); hiding
// it again is at once (audit LOGIN-TAB: never on the screen a moment more).
var revealMs = 120;

// Where everything is on a screen of width x height (in the units the
// caller draws in), exactly as simurvan.script places the bird and its
// passphrase field: the bird a third of the height, never wider than half
// the width, a little above the middle; the hairline under it, the
// feathers above it, nothing else (2026-12-10: no lock, no eye). `icon` is
// the size the few words under the field are set from. Every size
// follows the bird's, so a screen of any size or scale is the same picture.
function layout(width, height) {
    const s = Math.min(height * 0.34 / birdH, width * 0.5 / birdW);
    const w = Math.max(1, Math.floor(birdW * s)), h = Math.max(1, Math.floor(birdH * s));
    const x = Math.floor(width / 2 - w / 2), y = Math.floor(height / 2 - h / 2 - height * 0.03);
    const icon = Math.floor(Math.max(14, w * 0.055));
    const gap = Math.floor(w * 0.05);
    const lineMax = w * 1.1;
    const lineY = Math.floor(y + h + height * 0.06);
    const fh = Math.floor(Math.max(12, w * 0.06));
    const fw = Math.floor(Math.max(6, fh / 2));
    return {
        scale: s,
        x: x,
        y: y,
        width: w,
        height: h,
        lineY: lineY,
        lineMax: lineMax,
        lineRest: w * 0.36,
        lineStep: w * 0.03,
        // The hairline under a password, whatever its length (ADR 0081):
        // the rest and a step for each feather of the wing.
        lineOpen: Math.floor(Math.min(lineMax, w * 0.36 + wing * w * 0.03)),
        icon: icon,
        gap: gap,
        featherW: fw,
        featherH: fh,
        featherStep: fw + Math.floor(Math.max(3, w * 0.012)),
        featherY: Math.floor(lineY - gap * 0.6 - fh),
        // How high the wing's tips rise above its middle.
        wingLift: Math.round(fh * 0.6)
    };
}

// How long the hairline is with `count` characters typed (ADR 0081): at
// rest with nothing, open with anything, never longer or shorter for one
// character more or fewer.
function lineWidth(l, count) {
    return count > 0 ? l.lineOpen : Math.floor(l.lineRest);
}

// Where each feather of the wing stands, from left to right: its foot `x`
// from the screen's centre and `lift` above the feathers' line, its size
// (the outer feathers a little longer, as a wing's are), how far it is
// turned about its foot (`turn`, degrees, the image's own lean taken off)
// and whether its image is mirrored (the left half leans left).
function wingPlaces(l) {
    const half = (wing - 1) / 2;
    const out = [];
    for (let i = 0; i < wing; i++) {
        const t = (i - half) / half;
        const tilt = t * wingSpread;
        const mirror = t < 0;
        out.push({
            x: Math.sign(t) * Math.round(Math.abs(t) * half * l.featherStep * 1.05),
            lift: Math.round(l.wingLift * t * t),
            size: 0.88 + 0.3 * Math.abs(t),
            turn: mirror ? tilt + featherLean : tilt - featherLean,
            mirror: mirror
        });
    }
    return out;
}

// Which feathers are lit (true) after `step` keys of an attempt that began
// at `seed`: always wingLit of the wing, never a count of the characters.
function wingLight(seed, step) {
    const turn = (((seed + step * wingTurn) % wing) + wing) % wing;
    const out = [];
    for (let i = 0; i < wing; i++)
        out.push((i * wingStride + turn) % wing < wingLit);
    return out;
}

// No feather lit: nothing typed.
function wingDark() {
    const out = [];
    for (let i = 0; i < wing; i++)
        out.push(false);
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

// The words a failed login shows under the field. A wrong password says
// nothing: the hairline turns ember and the bird shivers. Anything else PAM
// said (a locked account, the text login a second prompt needs) is shown.
function failureWords(text) {
    const words = String(text || "").trim();
    return words === "Wrong password" ? "" : words;
}
