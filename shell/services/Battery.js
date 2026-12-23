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

// The line under it: the percent, the clock time it lasts until or fills
// by, and the power flowing.
function subline(s, nowMs) {
    const out = [s.percent + "%"];
    if (s.minutes > 0 && !s.full) {
        if (s.charging)
            out.push((s.limit > 0 ? "there" : "full") + " at about " + clockAfter(nowMs, s.minutes));
        else if (!s.plugged)
            out.push("until about " + clockAfter(nowMs, s.minutes));
    }
    if (s.watts >= 0.1)
        out.push(s.watts.toFixed(1) + " W " + (s.charging ? "in" : "out"));
    return out.join(" · ");
}

// Low enough to say so, and what to do.
function warning(percent, charging, plugged) {
    if (charging || plugged)
        return "";
    if (percent <= 5)
        return "Plug in now. The computer sleeps soon.";
    if (percent <= 15)
        return "Plug in soon.";
    return "";
}

// Health as a word, with the share of the new capacity.
function healthWord(pct) {
    if (pct <= 0)
        return "";
    if (pct >= 80)
        return "Good";
    if (pct >= 60)
        return "Worn";
    return "Replace soon";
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
// The choices, as the panel's three buttons show them.
function limitOptions(end) {
    return [
        { id: "limit", label: "Stop at " + end + "%", icon: "shield" },
        { id: "once", label: "100% once", icon: "zap" },
        { id: "full", label: "Always 100%", icon: "battery-charging" }
    ];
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
