.pragma library

// The Wi-Fi traffic as the graph draws it (ADR 0271): one point a second,
// newest last, the last 40. Each point is the bytes since the last
// reading over the real time between them, or null for a second nobody
// measured. A gap over 3 s (the machine slept, the shell was busy) puts a
// null for every second missed, up to the whole window, and starts the
// counter over: old points age out by time, and no speed is invented for
// the gap. A reading under 0.2 s after the last, or a counter that went
// back (the interface was reset), draws nothing and starts it over.

var KEEP = 40;

// c: { history: [bytes a second or null], last: bytes or -1, at: ms }.
// Returns the next c; the input is not changed.
function step(c, value, now) {
    var v = Number(value);
    if (value === null || value === undefined || String(value).trim() === "" || isNaN(v))
        return c;
    var history = c.history;
    var dt = (now - c.at) / 1000;
    if (c.last >= 0 && v >= c.last && dt > 0.2 && dt <= 3) {
        history = c.history.slice(-(KEEP - 1));
        history.push((v - c.last) / dt);
    } else if (c.last >= 0 && dt > 3) {
        var missed = Math.min(KEEP, Math.round(dt) - 1);
        history = c.history.slice();
        for (var i = 0; i < missed; i++)
            history.push(null);
        history = history.slice(-KEEP);
    }
    return { history: history, last: v, at: now };
}

// The newest measured speed, 0 when the newest second was not measured.
function latest(history) {
    var v = history.length ? history[history.length - 1] : null;
    return v === null || v === undefined ? 0 : v;
}

function empty() {
    return { history: [], last: -1, at: 0 };
}
