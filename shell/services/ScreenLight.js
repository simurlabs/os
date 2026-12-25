.pragma library
// An external screen's own brightness, over its cable (ADR 0314, 0317):
// which screens are asked, how the reply is read, and how the slider's
// writes are paced. Pure: the Display page runs the commands.

// The least time between two writes while the slider is dragged: a DDC
// write takes tens of milliseconds, and a screen given many in a row
// answers late or not at all.
var GAP = 200;

// Asked only for a screen that is on and is not the built-in one: the
// built-in screen's light is the backlight, the row above.
function asks(s) {
    return !!s && !s.internal && !s.disabled && typeof s.name === "string" && s.name !== "";
}

// `simurvan monitors brightness NAME` prints one line of JSON. Its percent
// is taken only for the screen asked and only as a whole number 0..100;
// anything else is no level (the row stays hidden).
function levelOf(text, name) {
    let j;
    try {
        j = JSON.parse(String(text || "").trim());
    } catch (e) {
        return null;
    }
    if (!j || j.output !== name)
        return null;
    const p = j.percent;
    return Number.isInteger(p) && p >= 0 && p <= 100 ? p : null;
}

// What a finished read says, by its exit code: 2 is a screen that cannot
// be set this way, kept so it is not asked again while the panel is open;
// another failure says nothing (asked again next time).
function readResult(code, text, name) {
    if (code === 0) {
        const p = levelOf(text, name);
        return p === null ? { kind: "none" } : { kind: "level", percent: p };
    }
    return code === 2 ? { kind: "unsupported" } : { kind: "none" };
}

function fresh() {
    return { wants: [], running: null, last: -1e12 };
}

// The pacing of writes, one writer for every screen. Events: { t: "move",
// name, percent, now }, { t: "done", now } (the write ended), { t: "tick",
// now } (the wait ended). Returns { st, start, wait }: `start` is the
// write to run now ({ name, percent }) or null; `wait` the ms until a tick
// is due, or 0. One write runs at a time and at most one starts per GAP.
// Each screen keeps its own last value, in the order the screens were
// moved, so a move on one screen never takes another's last value away
// (Greptile on #374): every drag ends where the hand let go.
function plan(st, ev) {
    const s = { wants: st.wants.slice(), running: st.running, last: st.last };
    if (ev.t === "move") {
        const w = { name: ev.name, percent: Math.max(0, Math.min(100, Math.round(ev.percent))) };
        const at = s.wants.findIndex(x => x.name === ev.name);
        if (at >= 0)
            s.wants[at] = w;
        else
            s.wants.push(w);
    } else if (ev.t === "done") {
        s.running = null;
    }
    if (s.running || s.wants.length === 0)
        return { st: s, start: null, wait: 0 };
    const gap = s.last + GAP - ev.now;
    if (gap > 0)
        return { st: s, start: null, wait: gap };
    const start = s.wants.shift();
    s.running = start;
    s.last = ev.now;
    return { st: s, start: start, wait: 0 };
}

// A level read from the screen is shown only while nothing for that
// screen is waiting or being written: the hand's value wins over a reply
// begun before it. Once this holds again after writes, the screen may be
// read (`settled`).
function takesRead(st, name) {
    return !st.wants.some(w => w.name === name) && !(st.running && st.running.name === name);
}
