.pragma library

// From the password to the desktop (ADR 0074): one progress line under
// the Simurgh, drawn first by the login screen and carried on by the
// desktop's own cover, filled by what has really happened, never by a
// clock. tests/shell_logic_test.sh runs these functions.
//
// Each step is a fact someone saw: the login screen sees the first three,
// the desktop's shell the rest. The line's length is the sum of the
// weights of the steps seen, so it can only grow, and it is full only when
// the desktop is complete (its wallpaper, island and rail on every
// screen). The weights are each step's usual share of the wait (ISO E2E,
// ADR 0048's measurement: the greeter's part is short, the session's
// start and the shell's load are most of it).

var steps = [
    { name: "accepted", weight: 0.08 },   // PAM said yes (greetd: readyToLaunch)
    { name: "launched", weight: 0.07 },   // greetd took the session (launched)
    { name: "compositor", weight: 0.25 }, // the desktop's Hyprland draws (the cover's first frame)
    { name: "shell", weight: 0.20 },      // the shell's QML is loaded
    { name: "theme", weight: 0.10 },      // the person's colours are read
    { name: "wallpaper", weight: 0.10 },  // the wallpaper is on every screen
    { name: "island", weight: 0.10 },     // the island is on every screen
    { name: "rail", weight: 0.10 }        // the rail is on every screen
];

// The steps the login screen can see; the cover starts after them.
var greeterSteps = ["accepted", "launched"];

// The line's length for a set of steps seen ({ name: true, ... }), 0 to 1.
// A name that is not a step counts nothing.
function progress(seen) {
    var p = 0;
    for (var i = 0; i < steps.length; i++)
        if (seen && seen[steps[i].name])
            p += steps[i].weight;
    return Math.min(1, Math.round(p * 1000) / 1000);
}

// Every step seen: the desktop is complete and the cover may go.
function complete(seen) {
    for (var i = 0; i < steps.length; i++)
        if (!seen || !seen[steps[i].name])
            return false;
    return true;
}

// What the line shows next: never less than it showed (a later step seen
// first must not make it shrink when an earlier one comes).
function shown(was, seen) {
    return Math.max(was || 0, progress(seen));
}

// The track's length under a bird of layout l (Zafaran.layout): the
// hairline at rest, which the field becomes after Enter.
function trackWidth(l) {
    return Math.floor(l.lineRest);
}

// How long the fill animates to a new length, in ms: quick, so the line
// follows what happens instead of a clock; none when motion is reduced.
function fillDuration(motion) {
    return motion > 0 ? Math.round(motion * 1.5) : 0;
}

// The cover's fade to the desktop (and back at logout), in ms: one
// monotonic cross-fade of 250 ms; at once when motion is reduced.
function fadeDuration(motion) {
    return motion > 0 ? 250 : 0;
}

// How long the cover waits for a step at most, in ms: then the desktop is
// shown as it is (a shell that never says it is ready must not keep the
// person in front of the bird).
var coverLimit = 8000;
