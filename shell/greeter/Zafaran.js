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
// The most feathers drawn: about as many as fit on the longest hairline.
var feathers = 24;

// Where everything is on a screen of width x height (in the units the
// caller draws in), exactly as simurvan.script places the bird and its
// passphrase field: the bird a third of the height, never wider than half
// the width, a little above the middle; the hairline under it; the lock at
// its left end, the eye at its right; the feathers above it. Every size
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
        icon: icon,
        gap: gap,
        lockX: Math.floor(width / 2 - lineMax / 2 - gap - icon),
        eyeX: Math.floor(width / 2 + lineMax / 2 + gap),
        iconY: Math.floor(lineY - icon / 2),
        featherW: fw,
        featherH: fh,
        featherStep: fw + Math.floor(Math.max(3, w * 0.012)),
        featherY: Math.floor(lineY - gap * 0.6 - fh)
    };
}

// How long the hairline is with `count` characters typed: it grows from
// its centre, a step a character, to the longest it gets.
function lineWidth(l, count) {
    return Math.floor(Math.min(l.lineMax, l.lineRest + Math.min(Math.max(count, 0), 32) * l.lineStep));
}

// How many feathers show for `count` characters.
function featherCount(count) {
    return Math.min(Math.max(count, 0), feathers);
}

// The words a failed login shows under the field. A wrong password says
// nothing: the hairline turns ember and the bird shivers. Anything else PAM
// said (a locked account, the text login a second prompt needs) is shown.
function failureWords(text) {
    const words = String(text || "").trim();
    return words === "Wrong password" ? "" : words;
}
