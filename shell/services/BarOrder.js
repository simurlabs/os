.pragma library

// The bar's cells in order (ADR 0282): three zones, the start (left, or the
// top of a bar on a side), the centre and the end, each a list of cell ids.
// Plain functions, so tests/shell_logic_test.sh runs them without
// Quickshell.

// The order the bar ships with: what you work in at the start, the time in
// the middle, the machine at the end.
const defaults = {
    start: ["launcher", "workspaces", "project", "window", "focus"],
    center: ["clock"],
    end: ["media", "notifications", "shelf", "dnd", "night", "awake", "mic", "shot", "record", "tray", "keyboard", "display", "sound", "bluetooth", "wifi", "battery", "updates"]
};
const zones = ["start", "center", "end"];

function copy(order) {
    return { start: order.start.slice(), center: order.center.slice(), end: order.end.slice() };
}

// A saved order made whole: ids the bar does not know are dropped, each id
// is kept once (its first place), and an id the save does not name (a
// cell added by an update) goes to its own zone, before the cell it
// follows in the defaults, or at the zone's end.
function normalize(saved, base) {
    const d = base || defaults;
    const known = [].concat(d.start, d.center, d.end);
    const out = { start: [], center: [], end: [] };
    const seen = {};
    for (const z of zones) {
        const list = saved && Array.isArray(saved[z]) ? saved[z] : [];
        for (const id of list) {
            if (typeof id !== "string" || known.indexOf(id) < 0 || seen[id]) continue;
            seen[id] = true;
            out[z].push(id);
        }
    }
    for (const z of zones) {
        d[z].forEach((id, i) => {
            if (seen[id]) return;
            seen[id] = true;
            // Before the next default neighbour already placed in this zone.
            let at = out[z].length;
            for (let j = i + 1; j < d[z].length; j++) {
                const k = out[z].indexOf(d[z][j]);
                if (k >= 0) { at = k; break; }
            }
            out[z].splice(at, 0, id);
        });
    }
    return out;
}

// The zone an id is in, or "".
function zoneOf(order, id) {
    for (const z of zones) if (order[z].indexOf(id) >= 0) return z;
    return "";
}

// `id` moved into `zone`, before `beforeId` ("" for the zone's end). The
// order given is not changed; a move onto itself gives an equal order.
function move(order, id, zone, beforeId) {
    if (zones.indexOf(zone) < 0 || zoneOf(order, id) === "" || id === beforeId) return copy(order);
    const out = copy(order);
    for (const z of zones) {
        const i = out[z].indexOf(id);
        if (i >= 0) out[z].splice(i, 1);
    }
    const at = beforeId ? out[zone].indexOf(beforeId) : -1;
    out[zone].splice(at < 0 ? out[zone].length : at, 0, id);
    return out;
}

function same(a, b) {
    return zones.every(z => a[z].length === b[z].length && a[z].every((id, i) => b[z][i] === id));
}

// Where a dragged cell would land. `cells` are the cells shown, each
// { id, zone, start, end } along the bar (x on a bar along an edge's
// length, y on a side), in order; `empty` gives an empty zone's place
// ({ start: 120, center: 800, end: 1500 }). The dragged cell itself is
// left out by the caller. Gives { zone, before } (before "" for the end of
// the zone) for the slot nearest to `pos`.
function slotAt(cells, empty, pos) {
    let best = null;
    const take = (zone, before, at) => {
        const d = Math.abs(pos - at);
        if (!best || d < best.d) best = { zone: zone, before: before, d: d };
    };
    for (const z of zones) {
        const own = cells.filter(c => c.zone === z);
        if (own.length === 0) {
            if (empty && empty[z] !== undefined) take(z, "", empty[z]);
            continue;
        }
        own.forEach(c => take(z, c.id, c.start));
        take(z, "", own[own.length - 1].end);
    }
    return best ? { zone: best.zone, before: best.before } : null;
}

// The screen edge nearest to a point on a w x h screen: where a dragged
// bar lands. A tie goes to the bottom, then the top: a bar along a long
// edge is the usual one.
const edges = ["bottom", "top", "left", "right"];
function edgeAt(x, y, w, h) {
    const d = { bottom: h - y, top: y, left: x, right: w - x };
    let best = "bottom";
    for (const e of edges) if (d[e] < d[best]) best = e;
    return best;
}

// Where each shown cell sits along a bar `length` long: `sizes` gives each
// shown cell's size (a cell not in it is hidden). The start zone from the
// start, the end zone up to the end, the centre in the middle but never
// over the other two. `pin` (the bar gives "clock", ADR 0353) is a cell
// of the centre zone whose own middle is the bar's middle: the centre
// cells before it run back from it, the ones after it on from it, so a
// cell dropped or carried beside it, or its own width changing, never
// moves it. Only when one side cannot fit its half does the centre slide
// as little as it must, so no cell ever lies over another. When the cells
// need more than the bar has (a bar on a side of a short screen, in bar
// mode), the zones follow one another from the start, moved back by
// `scroll` (0 up to the overflow). Gives
// { places: { id: { start, size } }, overflow }.
function layout(order, sizes, length, scroll, pin) {
    const total = { start: 0, center: 0, end: 0 };
    for (const z of zones)
        for (const id of order[z])
            if (sizes[id] !== undefined) total[z] += sizes[id];
    const overflow = Math.max(0, total.start + total.center + total.end - length);
    let at;
    if (overflow > 0) {
        const shift = Math.max(0, Math.min(scroll || 0, overflow));
        at = { start: -shift, center: total.start - shift, end: total.start + total.center - shift };
    } else {
        let mid = Math.round((length - total.center) / 2);
        if (pin && sizes[pin] !== undefined && order.center.indexOf(pin) >= 0) {
            // The centre cells before the pin, then the pin on the middle.
            let before = 0;
            for (const id of order.center) {
                if (id === pin) break;
                if (sizes[id] !== undefined) before += sizes[id];
            }
            mid = Math.round((length - sizes[pin]) / 2) - before;
        }
        at = { start: 0, center: Math.max(total.start, Math.min(mid, length - total.end - total.center)), end: length - total.end };
    }
    const places = {};
    for (const z of zones) {
        let p = Math.round(at[z]);
        for (const id of order[z]) {
            if (sizes[id] === undefined) continue;
            places[id] = { start: p, size: sizes[id] };
            p += sizes[id];
        }
    }
    return { places: places, overflow: overflow };
}

// The bar's look (ADR 0377): Strip runs the whole edge, square; Float is
// the same strip lifted off the edge, its ends softly curved; Island is
// three curved pieces, the start, the centre and the end, the wallpaper
// between them; Capsule is one piece in the middle, round ends, as long as
// its cells; Bare has no strip at all, the cells on the wallpaper.
const styles = ["strip", "float", "island", "capsule", "bare"];
function style(name) {
    return styles.indexOf(name) >= 0 ? name : "strip";
}
// How far the bar stands off its edge (and off the screen's corners).
function inset(name) {
    const s = style(name);
    return s === "float" || s === "island" || s === "capsule" ? 8 : 0;
}
// The radius of a piece of the bar: two fifths of its thickness, so the
// curve looks the same at any height; a capsule's ends are half circles.
function curve(name, thickness) {
    const s = style(name);
    if (s === "capsule")
        return thickness / 2;
    return s === "float" || s === "island" ? Math.round(thickness * 0.4) : 0;
}
// The cells packed together in the middle (Capsule): the three zones end
// to end, the whole run centred on the bar. When they do not fit, the
// bar's own layout (which scrolls) as on every other style.
function packed(order, sizes, length, scroll) {
    let total = 0;
    for (const z of zones)
        for (const id of order[z])
            if (sizes[id] !== undefined) total += sizes[id];
    if (total >= length)
        return layout(order, sizes, length, scroll, "");
    const r = layout(order, sizes, total, 0, "");
    const shift = Math.round((length - total) / 2);
    for (const id in r.places)
        r.places[id].start += shift;
    return r;
}
// Where each zone's cells run, { from, to } along the bar, or null for a
// zone with none shown: Island draws one piece behind each.
function pieces(order, places) {
    const out = {};
    for (const z of zones) {
        let from = Infinity, to = -Infinity;
        for (const id of order[z]) {
            const p = places[id];
            if (!p || p.size <= 0) continue;
            from = Math.min(from, p.start);
            to = Math.max(to, p.start + p.size);
        }
        out[z] = from < to ? { from: from, to: to } : null;
    }
    return out;
}
// The run of every shown cell, { from, to }, or null: Capsule's one piece.
function span(places) {
    let from = Infinity, to = -Infinity;
    for (const id in places) {
        const p = places[id];
        if (!p || p.size <= 0) continue;
        from = Math.min(from, p.start);
        to = Math.max(to, p.start + p.size);
    }
    return from < to ? { from: from, to: to } : null;
}
// The pieces to draw: each run kept inside the bar's length, and, with
// `was` (the pieces drawn now, while cells slide), as long as both, so a
// piece never lets go of a cell still on its way. A run with nothing left
// inside the bar is none.
function settleRuns(was, next, length) {
    const out = {};
    for (const k in next) {
        let r = next[k];
        const w = was ? was[k] : null;
        if (r && w) r = { from: Math.min(r.from, w.from), to: Math.max(r.to, w.to) };
        else if (!r && w) r = w;
        if (r) {
            const from = Math.max(0, r.from), to = Math.min(length, r.to);
            r = from < to ? { from: from, to: to } : null;
        }
        out[k] = r;
    }
    return out;
}
