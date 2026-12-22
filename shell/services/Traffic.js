.pragma library

// The Wi-Fi traffic as the graph draws it (ADR 0271): one reading of a
// byte counter at a time, the speed the bytes since the last reading over
// the real time between them. A gap over 3 s (the machine slept, the
// shell was busy), a reading under 0.2 s after the last, or a counter
// that went back (the interface was reset) starts the counter over
// instead of drawing a speed nobody saw.

var KEEP = 40;

// c: { history: [bytes a second], last: bytes or -1, at: ms }.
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
    }
    return { history: history, last: v, at: now };
}

function empty() {
    return { history: [], last: -1, at: 0 };
}
