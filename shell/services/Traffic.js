.pragma library

// The Wi-Fi traffic as the graph draws it (ADR 0271): one point a second,
// newest last, the last KEEP. A point is the bytes since the last reading
// over the real time between the two, or null for a second nobody
// measured, where the graph's line breaks. No speed is ever invented.

var KEEP = 40;
// Longest time between two readings that still makes one point (s).
var MAX_GAP = 3;
// Shortest time between two readings worth a point (s): a reading sooner
// than this only moves the counter on.
var MIN_GAP = 0.2;

function empty() {
    return { history: [], last: -1, at: 0 };
}

// The history with these points added at the end, the last KEEP kept.
function appended(history, points) {
    return history.concat(points).slice(-KEEP);
}

// The history after one reading of the counter at `now` (ms):
//   - the first reading only starts the counter;
//   - a gap over MAX_GAP (the machine slept, the shell was busy): a null
//     for each second missed, up to the whole window, so old points age
//     out by time;
//   - a counter that went back (the interface was reset): one null, the
//     interval nobody measured;
//   - a reading under MIN_GAP after the last: nothing;
//   - else the speed in bytes a second.
// Every reading but a broken one becomes the counter's new start.
// Returns the next c; c itself is not changed.
function step(c, value, now) {
    if (value === null || value === undefined || String(value).trim() === "")
        return c;
    var v = Number(value);
    if (isNaN(v))
        return c;
    var next = { history: c.history, last: v, at: now };
    if (c.last < 0)
        return next;
    var dt = (now - c.at) / 1000;
    if (dt > MAX_GAP) {
        var missed = Math.min(KEEP, Math.round(dt) - 1);
        next.history = appended(c.history, new Array(missed).fill(null));
    } else if (v < c.last) {
        next.history = appended(c.history, [null]);
    } else if (dt > MIN_GAP) {
        next.history = appended(c.history, [(v - c.last) / dt]);
    }
    return next;
}

// The newest measured speed, 0 when the newest second was not measured.
function latest(history) {
    var v = history.length ? history[history.length - 1] : null;
    return v === null || v === undefined ? 0 : v;
}

// The interface to read: a connected Wi-Fi device NetworkManager knows
// (the one the panel's link names when several are), none when it knows
// Wi-Fi devices but none is connected, and the link's own interface only
// where it knows no Wi-Fi device at all. devices: [{ name, connected }].
function pickDevice(devices, linkDevice) {
    var connected = devices.filter(function (d) { return d.connected && d.name; });
    if (connected.length) {
        var named = connected.filter(function (d) { return d.name === linkDevice; });
        return (named.length ? named[0] : connected[0]).name;
    }
    if (devices.length)
        return "";
    return linkDevice || "";
}

// ---- ADR 0294: the speed test in the fewest true digits.

// Megabits a second as a tile says them: one decimal under 10, whole above.
function mbit(v) {
    if (!(v > 0))
        return "0";
    return v < 10 ? v.toFixed(1) : String(Math.round(v));
}
// The test's answer: "↓93 ↑41" (Mbit/s).
function speedWords(downMbps, upMbps) {
    return "↓" + mbit(downMbps) + " ↑" + mbit(upMbps);
}
// While the test runs, the rate the line moves right now, from the same
// byte counters as the panel's rates: down while it downloads, up while it
// uploads (whichever is moving more).
function liveSpeed(downBps, upBps) {
    const d = (downBps || 0) * 8 / 1e6, u = (upBps || 0) * 8 / 1e6;
    return u > d ? "↑" + mbit(u) : "↓" + mbit(d);
}
