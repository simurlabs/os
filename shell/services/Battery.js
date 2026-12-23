.pragma library

// What the Battery panel says (ADR 0215), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell or UPower.

function duration(minutes) {
    if (minutes === null || minutes === undefined || minutes <= 0)
        return "";
    const h = Math.floor(minutes / 60), m = minutes % 60;
    return h > 0 ? h + "h " + m + "m" : m + "m";
}

// The clock time a number of minutes from now, as 24-hour HH:MM.
function clockAfter(nowMs, minutes) {
    const d = new Date(nowMs + minutes * 60000);
    const hh = String(d.getHours()).padStart(2, "0"), mm = String(d.getMinutes()).padStart(2, "0");
    return hh + ":" + mm;
}

// The large line: how long, in words. `limit` is the stop percent when the
// charge limit is on, else 0.
function headline(s) {
    if (s.full || (s.limit > 0 && s.plugged && !s.charging && s.percent >= s.limit - 1))
        return s.limit > 0 && s.percent < 99 ? "Held at " + s.limit + "%" : "Fully charged";
    if (s.charging) {
        if (s.limit > 0 && s.minutes > 0)
            return "Stops at " + s.limit + "%";
        return s.minutes > 0 ? "Full in " + duration(s.minutes) : "Charging";
    }
    if (s.plugged)
        return "Plugged in";
    return s.minutes > 0 ? duration(s.minutes) + " left" : "On battery";
}

// Low enough to say so, and what to do.
function warning(percent, charging, plugged) {
    if (charging || plugged)
        return "";
    if (percent <= 5)
        return "Plug in now";
    if (percent <= 15)
        return "Plug in soon";
    return "";
}

// What each power mode does, in one honest line; a pick held against the
// automatic choice says how long it holds (ADR 0261).
function modeLine(id, held) {
    if (held)
        return "Held until you plug in, unplug or run low.";
    switch (id) {
    case "power-saver":
        return "Lasts longer; a little slower.";
    case "performance":
        return "Fastest; the battery runs down sooner.";
    case "balanced":
        return "Speed when it is needed, quiet otherwise.";
    }
    return "";
}

// Whether the mode in use is the person's own pick against the automatic
// choice: `auto` is `simurvan status`'s power_auto ({ on, target }), null
// without a battery; the target is there while the service runs.
function held(auto, current) {
    return auto !== null && auto !== undefined && auto.on && !!auto.target && !!current && current !== auto.target;
}

// UPower's history (busctl --json=short, a(udu): time, percent, state),
// newest first, as points from `fromS` to `toS` on 0..1 for the graph:
// x by time, y by percent, and whether it was charging (state 1) or full
// on power (4). Points outside the window and empty readings are dropped.
function historyPoints(rows, fromS, toS) {
    const span = Math.max(1, toS - fromS);
    const out = [];
    for (const r of rows || []) {
        if (!r || r.length < 3 || r[0] < fromS || r[0] > toS || r[1] <= 0)
            continue;
        out.push({ x: (r[0] - fromS) / span, y: Math.max(0, Math.min(100, r[1])) / 100, charging: r[2] === 1 || r[2] === 4 });
    }
    out.sort((a, b) => a.x - b.x);
    return out;
}

// The stretches on power, as [x0, x1] pairs, for the graph's shading.
function chargingSpans(points) {
    const spans = [];
    let start = -1;
    for (let i = 0; i < points.length; i++) {
        if (points[i].charging && start < 0)
            start = points[i].x;
        if (!points[i].charging && start >= 0) {
            spans.push([start, points[i].x]);
            start = -1;
        }
    }
    if (start >= 0 && points.length)
        spans.push([start, points[points.length - 1].x]);
    return spans;
}

// The charge limit's three ways (ADR 0278): "limit" stops at the
// battery's end threshold, "once" charges to full this one time and then
// goes back to the limit by itself, "full" always charges to 100 %.
function limitMode(limitOn, once) {
    if (limitOn) return "limit";
    return once ? "once" : "full";
}
// "Once" is over the next time the battery is full (UPower state 4, or
// 99 % and more): the limit comes back then, so a laptop never stays at
// 100 % on the charger for days. Unplugged before that, it waits for the
// next full charge; chosen while already full, it is over at once.
function onceDone(state, percent) {
    return state === 4 || percent >= 99;
}
// What the row says after a choice.
function limitSaid(mode, end) {
    return ({ limit: "Stops at " + end + "%", once: "Charges to 100% once", full: "Charges to 100%" })[mode] || "";
}

// ADR 0286: the hero's second line, only the clock time: when the battery
// runs out, or when charging reaches full (or the limit). Nothing when
// there is no honest estimate.
function clockLine(s, nowMs) {
    if (s.minutes <= 0 || s.full)
        return "";
    if (s.charging)
        return (s.limit > 0 ? s.limit + "% at " : "Full at ") + clockAfter(nowMs, s.minutes);
    if (!s.plugged)
        return "Until " + clockAfter(nowMs, s.minutes);
    return "";
}

// ADR 0286: health is said only when it matters: worn or worse.
function wornLine(pct) {
    if (pct <= 0 || pct >= 80)
        return "";
    return (pct >= 60 ? "Battery worn" : "Battery needs replacing") + " · holds " + Math.round(pct) + "% of new";
}

// ADR 0286: the charge choices in the fewest words.
function chargeOptions(end) {
    return [
        { id: "limit", label: end + "%", icon: "shield" },
        { id: "once", label: "100% once", icon: "zap" },
        { id: "full", label: "100%", icon: "battery-charging" }
    ];
}

// ADR 0286: the power modes, short.
function modeOptions(hasPerformance) {
    const all = [
        { id: "power-saver", label: "Saver", icon: "leaf" },
        { id: "balanced", label: "Balanced", icon: "gauge" },
        { id: "performance", label: "Performance", icon: "rocket" }
    ];
    return all.filter(p => p.id !== "performance" || hasPerformance);
}

// ADR 0286: the curve always ends at the charge shown above it: the
// history's newest reading can be minutes old, so now is added (or
// replaces a reading at the same place).
function withNow(points, percent, charging) {
    const out = (points || []).filter(q => q.x < 0.999);
    if (out.length === 0)
        return [];
    out.push({ x: 1, y: Math.max(0, Math.min(100, percent)) / 100, charging: charging });
    return out;
}

// Greptile on #340: where the graph draws, leaving r pixels clear on
// every side the dot can reach (right, top and bottom), so the dot and its
// halo are whole at 100% and at 0% alike. Returns { w, top, bottom }; a
// share y in 0..1 sits at top + (1 - y) * (bottom - top).
function plotArea(width, height, r) {
    const top = r, bottom = Math.max(top, height - r);
    return { w: Math.max(0, width - r), top: top, bottom: bottom };
}

// ADR 0286: a smooth curve through the points that never overshoots
// (monotone cubic, Fritsch and Carlson): a charge that stays at 80% draws
// flat, never a bump above it. Each segment as [x0, y0, c1x, c1y, c2x,
// c2y, x1, y1] on the points' own 0..1 scale.
function smoothSegments(points) {
    const n = points.length;
    if (n < 2)
        return [];
    const dx = [], m = [];
    for (let i = 0; i < n - 1; i++) {
        dx.push(Math.max(1e-6, points[i + 1].x - points[i].x));
        m.push((points[i + 1].y - points[i].y) / dx[i]);
    }
    const tan = [m[0]];
    for (let i = 1; i < n - 1; i++)
        tan.push(m[i - 1] * m[i] <= 0 ? 0 : (3 * (dx[i - 1] + dx[i])) / ((2 * dx[i] + dx[i - 1]) / m[i - 1] + (dx[i] + 2 * dx[i - 1]) / m[i]));
    tan.push(m[n - 2]);
    const out = [];
    for (let i = 0; i < n - 1; i++) {
        const a = points[i], b = points[i + 1], h = dx[i] / 3;
        out.push([a.x, a.y, a.x + h, a.y + tan[i] * h, b.x - h, b.y - tan[i + 1] * h, b.x, b.y]);
    }
    return out;
}

// ADR 0286: readings softened over their neighbours (a centred average of
// `k` on each side) so the curve flows, its ends kept exactly: the first
// reading and now.
function soften(points, k) {
    const n = points.length;
    if (n < 3 || k < 1)
        return points;
    const out = [];
    for (let i = 0; i < n; i++) {
        if (i === 0 || i === n - 1) {
            out.push(points[i]);
            continue;
        }
        const r = Math.min(k, i, n - 1 - i);
        let s = 0;
        for (let j = i - r; j <= i + r; j++)
            s += points[j].y;
        out.push({ x: points[i].x, y: s / (2 * r + 1), charging: points[i].charging });
    }
    return out;
}
