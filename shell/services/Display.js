.pragma library

// What the Display panel says (ADR 0214), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell or Hyprland.

// A screen's name a person reads: the built-in one is "Built-in screen",
// another by its own name.
function screenTitle(s) {
    if (!s)
        return "";
    return s.internal ? "Built-in screen" : (String(s.title || "").trim() || s.name || "Screen");
}

// The short word on the map and chips.
function screenWord(s) {
    if (!s)
        return "";
    return s.internal ? "Built-in" : (String(s.title || "").trim() || s.name || "Screen");
}

function sizeText(w, h) {
    return w + " × " + h;
}

// A scale step (120 is 1×) as a person writes it.
function scaleText(step) {
    return String(Math.round(step / 120 * 100) / 100) + "×";
}

// The space a mode leaves at a scale, turned when the screen is.
function space(w, h, step, turn) {
    const sw = Math.round(w * 120 / step), sh = Math.round(h * 120 / step);
    return turn % 2 === 1 ? sh + " × " + sw : sw + " × " + sh;
}

// How a refresh rate feels, in a word.
function rateWord(hz) {
    if (hz >= 100)
        return "smooth";
    if (hz >= 70)
        return "smoother";
    return "standard";
}

// The line under the screen's name: size and rate, text size and space.
function summary(w, h, hz, step, turn) {
    const parts = [sizeText(w, h) + " at " + Math.round(hz) + " Hz", "text " + scaleText(step) + ", space of " + space(w, h, step, turn)];
    return parts.join(" · ");
}

// Rotation, as the chips name it: one short word each, so the four sit
// on one line (ADR 0337).
function turnShort(t) {
    return ["Normal", "Right", "Flipped", "Left"][((t % 4) + 4) % 4];
}

// A pending change, said as what will change ("120 Hz to 60 Hz").
function changeLine(fromHz, toHz, fromSize, toSize, fromStep, toStep, fromTurn, toTurn) {
    const out = [];
    if (fromSize !== toSize)
        out.push(fromSize.replace("x", " × ") + " to " + toSize.replace("x", " × "));
    if (Math.abs(fromHz - toHz) >= 0.01)
        out.push(Math.round(fromHz) + " Hz to " + Math.round(toHz) + " Hz");
    if (fromStep !== toStep)
        out.push("text " + scaleText(fromStep) + " to " + scaleText(toStep));
    if (fromTurn !== toTurn)
        out.push(turnShort(fromTurn) + " to " + turnShort(toTurn));
    return out.join(", ");
}

// ---- ADR 0254: the layout, as plain functions over drafts.
// A draft is one screen as the panel would have it: { name, enabled,
// mirror, w, h, refresh, step, turn, x, y, vrr }. Places and sizes are in
// logical pixels (the mode over the scale, turned), as Hyprland lays
// screens out.

// A screen from `simurvan monitors list` as a draft.
function draftOf(s) {
    return {
        name: s.name,
        enabled: !s.disabled,
        mirror: s.mirror || "",
        w: s.width,
        h: s.height,
        refresh: s.refresh,
        step: s.scale,
        turn: s.transform || 0,
        x: s.x,
        y: s.y,
        vrr: s.vrr || 0
    };
}

// On, with a picture of its own (not a copy): placed in the layout.
function shows(d) {
    return !!d && d.enabled && !d.mirror;
}

// Its logical size, turned.
function logical(d) {
    const w = Math.round(d.w * 120 / d.step), h = Math.round(d.h * 120 / d.step);
    return (d.turn % 2 === 1) ? { w: h, h: w } : { w: w, h: h };
}

function rectOf(d, x, y) {
    const s = logical(d);
    const px = x === undefined ? d.x : x, py = y === undefined ? d.y : y;
    return { x0: px, y0: py, x1: px + s.w, y1: py + s.h };
}

function spans(a0, a1, b0, b1) {
    return Math.max(a0, b0) < Math.min(a1, b1);
}

function overlaps(a, b) {
    return spans(a.x0, a.x1, b.x0, b.x1) && spans(a.y0, a.y1, b.y0, b.y1);
}

// Two pictures share an edge (a corner alone is not enough: the pointer
// could not cross it).
function touches(a, b) {
    return ((a.x1 === b.x0 || b.x1 === a.x0) && spans(a.y0, a.y1, b.y0, b.y1))
        || ((a.y1 === b.y0 || b.y1 === a.y0) && spans(a.x0, a.x1, b.x0, b.x1));
}

// The places screen i can take beside the screens in `others` (indexes):
// on each side of each, at its start, centre or end, never overlapping any.
function candidates(drafts, i, others) {
    const me = logical(drafts[i]);
    const out = [];
    for (const j of others) {
        const o = rectOf(drafts[j]);
        const xs = [o.x0, Math.round((o.x0 + o.x1 - me.w) / 2), o.x1 - me.w];
        const ys = [o.y0, Math.round((o.y0 + o.y1 - me.h) / 2), o.y1 - me.h];
        for (const y of ys) {
            out.push({ x: o.x1, y: y });
            out.push({ x: o.x0 - me.w, y: y });
        }
        for (const x of xs) {
            out.push({ x: x, y: o.y1 });
            out.push({ x: x, y: o.y0 - me.h });
        }
    }
    return out.filter(c => others.every(j => !overlaps(rectOf(drafts[i], c.x, c.y), rectOf(drafts[j]))));
}

function othersShown(drafts, i) {
    const out = [];
    for (let j = 0; j < drafts.length; j++)
        if (j !== i && shows(drafts[j]))
            out.push(j);
    return out;
}

// Where screen i lands when dropped at (x, y): the nearest place beside
// another screen; its own place when it is the only screen.
function snap(drafts, i, x, y) {
    const others = othersShown(drafts, i);
    if (others.length === 0)
        return { x: 0, y: 0 };
    let best = null, bd = Infinity;
    for (const c of candidates(drafts, i, others)) {
        const d = Math.hypot(c.x - x, c.y - y);
        if (d < bd) {
            bd = d;
            best = c;
        }
    }
    return best || { x: x, y: y };
}

// Screen i moved one place toward `dir` ("left", "right", "up", "down")
// with the keyboard: the nearest place that way, or null at the end.
function nudge(drafts, i, dir) {
    const others = othersShown(drafts, i);
    const d = drafts[i];
    const ax = dir === "left" ? -1 : dir === "right" ? 1 : 0;
    const ay = dir === "up" ? -1 : dir === "down" ? 1 : 0;
    let best = null, bd = Infinity;
    for (const c of candidates(drafts, i, others)) {
        const dx = c.x - d.x, dy = c.y - d.y;
        const along = dx * ax + dy * ay;
        if (along < 1)
            continue;
        const across = Math.abs(ax !== 0 ? dy : dx);
        const score = along + 2 * across;
        if (score < bd) {
            bd = score;
            best = c;
        }
    }
    return best;
}

// Whether the change to screen i is only a move: the same size, another
// place. A dragged or nudged screen, not one that grew or shrank.
function onlyMoved(out, i, prev) {
    if (!prev || i === undefined || i < 0 || !prev[i] || !out[i] || !shows(prev[i]) || !shows(out[i]))
        return false;
    const a = logical(out[i]), b = logical(prev[i]);
    return a.w === b.w && a.h === b.h && (out[i].x !== prev[i].x || out[i].y !== prev[i].y);
}

// The screens in `order` placed one by one: one that fits where it is
// stays; else it goes beside a screen it was beside before (`besides`),
// else to the nearest place that fits.
function place(out, order, besides) {
    const placed = [];
    const fitsAt = (i, x, y) => {
        const r = rectOf(out[i], x, y);
        return placed.every(j => !overlaps(r, rectOf(out[j]))) && placed.some(j => touches(r, rectOf(out[j])));
    };
    for (const i of order) {
        if (placed.length > 0 && !fitsAt(i, out[i].x, out[i].y)) {
            let best = besides(i, placed).find(c => fitsAt(i, c.x, c.y)) || null;
            if (!best) {
                let bd = Infinity;
                for (const c of candidates(out, i, placed)) {
                    const dd = Math.hypot(c.x - out[i].x, c.y - out[i].y);
                    if (dd < bd) {
                        bd = dd;
                        best = c;
                    }
                }
            }
            if (best) {
                out[i].x = best.x;
                out[i].y = best.y;
            }
        }
        placed.push(i);
    }
    return placed;
}

// The screens with a picture of their own, left to right, then top to
// bottom; `first` ahead of them all.
function shownOrder(out, first, skip) {
    const order = [];
    for (let i = 0; i < out.length; i++)
        if (i !== skip && shows(out[i]))
            order.push(i);
    order.sort((a, b) => (a === first ? -1 : b === first ? 1 : (out[a].x - out[b].x) || (out[a].y - out[b].y)));
    return order;
}

// The layout moved so it starts at 0,0.
function atOrigin(out) {
    const placed = [];
    for (let i = 0; i < out.length; i++)
        if (shows(out[i]))
            placed.push(i);
    if (placed.length > 0) {
        const mx = Math.min.apply(null, placed.map(i => out[i].x));
        const my = Math.min.apply(null, placed.map(i => out[i].y));
        for (const i of placed) {
            out[i].x -= mx;
            out[i].y -= my;
        }
    }
    return out;
}

// A screen moved (dragged or nudged) lands where it was dropped: beside
// the screen it touches there, at the same offset, once the others have
// closed up the place it left, in their own order. Null when it touches
// none or would overlap one once they closed up.
function settleMove(drafts, first, prev) {
    const out = drafts.map(d => Object.assign({}, d));
    const me = rectOf(out[first]);
    let anchor = -1;
    for (const j of shownOrder(out, -1, first)) {
        if (touches(me, rectOf(out[j]))) {
            anchor = j;
            break;
        }
    }
    if (anchor < 0)
        return null;
    const dx = out[first].x - out[anchor].x, dy = out[first].y - out[anchor].y;
    const rest = place(out, shownOrder(out, -1, first), () => []);
    out[first].x = out[anchor].x + dx;
    out[first].y = out[anchor].y + dy;
    const r = rectOf(out[first]);
    if (rest.some(j => overlaps(r, rectOf(out[j]))))
        return null;
    return atOrigin(out);
}

// The drafts made whole again after a change: every screen with a picture
// of its own touching the ones placed before it, none overlapping. A
// screen moved (only its place changed) lands where it was dropped and the
// others close up in their own order (settleMove). Otherwise a screen that
// already fits keeps its place; one that was beside another before the
// change (`prev`, the drafts before it) stays beside it, moved along as
// that one grew or shrank (as ADR 0150 does for a rescaled screen); else
// it goes to the nearest place that fits. Then the whole layout is moved
// so it starts at 0,0. `first`, when given, is placed first and keeps its
// place (the screen just moved or changed).
function settle(drafts, first, prev) {
    if (onlyMoved(drafts, first, prev)) {
        const moved = settleMove(drafts, first, prev);
        if (moved)
            return moved;
    }
    const out = drafts.map(d => Object.assign({}, d));
    const moving = onlyMoved(drafts, first, prev);
    // Where i stays beside a screen it was beside before the change; never
    // beside the screen just moved, which left its neighbours on purpose.
    const besides = (i, placed) => {
        const res = [];
        if (!prev || !prev[i] || !shows(prev[i]))
            return res;
        const pi = rectOf(prev[i]), me = logical(out[i]);
        for (const j of placed) {
            if (!prev[j] || !shows(prev[j]) || (moving && j === first))
                continue;
            const pj = rectOf(prev[j]), nj = rectOf(out[j]);
            const dx = nj.x0 - pj.x0, dy = nj.y0 - pj.y0;
            if (spans(pi.y0, pi.y1, pj.y0, pj.y1)) {
                if (pi.x0 === pj.x1)
                    res.push({ x: nj.x1, y: out[i].y + dy });
                if (pi.x1 === pj.x0)
                    res.push({ x: nj.x0 - me.w, y: out[i].y + dy });
            }
            if (spans(pi.x0, pi.x1, pj.x0, pj.x1)) {
                if (pi.y0 === pj.y1)
                    res.push({ x: out[i].x + dx, y: nj.y1 });
                if (pi.y1 === pj.y0)
                    res.push({ x: out[i].x + dx, y: nj.y0 - me.h });
            }
        }
        return res;
    };
    place(out, shownOrder(out, first, -1), besides);
    return atOrigin(out);
}

function box(drafts) {
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    for (const d of drafts) {
        if (!shows(d))
            continue;
        const r = rectOf(d);
        x0 = Math.min(x0, r.x0);
        y0 = Math.min(y0, r.y0);
        x1 = Math.max(x1, r.x1);
        y1 = Math.max(y1, r.y1);
    }
    if (x0 === Infinity)
        return { x: 0, y: 0, w: 1, h: 1 };
    return { x: x0, y: y0, w: Math.max(1, x1 - x0), h: Math.max(1, y1 - y0) };
}

// The number each screen wears on the map and when identified: the
// pictures from left to right (then top to bottom), then the rest.
function numbers(drafts) {
    const idx = drafts.map((d, i) => i);
    idx.sort((a, b) => {
        const sa = shows(drafts[a]) ? 0 : 1, sb = shows(drafts[b]) ? 0 : 1;
        return (sa - sb) || (drafts[a].x - drafts[b].x) || (drafts[a].y - drafts[b].y) || (drafts[a].name < drafts[b].name ? -1 : 1);
    });
    const out = {};
    idx.forEach((i, n) => out[drafts[i].name] = n + 1);
    return out;
}

// Whether a draft differs from the screen as it is.
function differs(s, d) {
    const now = draftOf(s);
    return now.enabled !== d.enabled || now.mirror !== d.mirror || now.w !== d.w || now.h !== d.h
        || Math.abs(now.refresh - d.refresh) >= 0.01 || now.step !== d.step || now.turn !== d.turn
        || (d.enabled && !d.mirror && (now.x !== d.x || now.y !== d.y)) || now.vrr !== d.vrr;
}

// The layout `simurvan monitors try --layout` takes: the screens that
// change, and the main screen when it changes.
function layoutJson(screens, drafts, main) {
    const out = [];
    for (let i = 0; i < screens.length; i++) {
        const s = screens[i], d = drafts[i];
        if (!differs(s, d))
            continue;
        const c = { output: d.name, mode: d.w + "x" + d.h + "@" + d.refresh, scale: d.step / 120, transform: d.turn, x: d.x, y: d.y, enabled: d.enabled, mirror: d.mirror };
        if (s.vrr_capable)
            c.vrr = d.vrr;
        out.push(c);
    }
    const j = { screens: out };
    const nowMain = (screens.find(s => s.main) || {}).name || "";
    if (main && main !== nowMain)
        j.main = main;
    return JSON.stringify(j);
}

// Variable refresh, as the chips name it.
function vrrWord(v) {
    return ["Off", "On", "Full screen only"][v] || "Off";
}

// A screen's state in a few words, for the map and the rows: off, off
// under the closed lid (a built-in screen off that the panel did not turn
// off while another screen shows), a copy, or its size.
function stateLine(s, d, all, drafts) {
    if (!d)
        return "";
    if (!d.enabled) {
        if (s && s.internal && s.disabled && !s.turned_off && d.enabled === !s.disabled)
            return "Off while the lid is closed";
        return "Off";
    }
    if (d.mirror) {
        const i = drafts.findIndex(x => x.name === d.mirror);
        return "Copy of " + (i >= 0 ? screenWord(all[i]) : d.mirror);
    }
    return sizeText(d.w, d.h) + " · " + Math.round(d.refresh) + " Hz";
}

// What a change waiting will do, across every screen: the chosen screen's
// own change (changeLine), else how many screens change.
function pendingLine(screens, drafts, main, at) {
    const n = screens.filter((s, i) => differs(s, drafts[i])).length;
    const nowMain = (screens.find(s => s.main) || {}).name || "";
    const mainMoves = main && main !== nowMain;
    if (n === 0 && !mainMoves)
        return "";
    const parts = [];
    if (at >= 0 && differs(screens[at], drafts[at])) {
        const s = screens[at], d = drafts[at];
        if (!d.enabled && !s.disabled)
            parts.push("turned off");
        else if (d.enabled && s.disabled)
            parts.push("turned on");
        else if (d.mirror !== (s.mirror || ""))
            parts.push(d.mirror ? "shows a copy" : "shows its own picture");
        const c = changeLine(s.refresh, d.refresh, s.width + "x" + s.height, d.w + "x" + d.h, s.scale, d.step, s.transform || 0, d.turn);
        if (c)
            parts.push(c);
        if ((s.vrr || 0) !== d.vrr)
            parts.push("variable refresh " + vrrWord(d.vrr).toLowerCase());
        if (parts.length === 0)
            parts.push("moved");
    }
    const others = n - (at >= 0 && differs(screens[at], drafts[at]) ? 1 : 0);
    if (others > 0)
        parts.push(others === 1 ? "1 other screen changes" : others + " other screens change");
    if (mainMoves) {
        const i = screens.findIndex(s => s.name === main);
        parts.push(screenWord(screens[i]) + " becomes the main screen");
    }
    const line = parts.join(", ");
    return line.charAt(0).toUpperCase() + line.slice(1);
}

// Review of #341: whether item sits inside (or is) container, by its
// parents; for the panel's first keyboard stop.
function isInside(item, container) {
    for (let p = item; p; p = p.parent)
        if (p === container)
            return true;
    return false;
}

// ADR 0287: the text sizes worth offering: whole and quarter steps (1×,
// 1.25×, 1.5×, 1.75×, 2× ...; a step is 1/120, so a quarter is 30), and
// the ones in use or chosen, so a screen never loses the size it has. In
// their order.
function niceScales(steps, keep) {
    return (steps || []).filter(x => x % 30 === 0 || (keep || []).indexOf(x) >= 0);
}

// A diagonal a person reads (ADR 0322): whole inches as a whole number,
// else one decimal (27, 15.6).
function inchText(x) {
    const r = Math.round(Number(x) * 10) / 10;
    return Number.isInteger(r) ? String(r) : r.toFixed(1);
}

// The chosen screen's facts (ADR 0322): its resolution, its diagonal and
// pixel density (from its EDID, ADR 0321; both empty when unknown, never
// one without the other) and its refresh, as whole Hz. Null without a
// screen or a mode.
function facts(s) {
    if (!s || !(s.width > 0) || !(s.height > 0))
        return null;
    const sized = Number(s.inches) > 0 && Number(s.ppi) > 0;
    return {
        res: sizeText(s.width, s.height),
        inches: sized ? inchText(s.inches) : "",
        ppi: sized ? String(Math.round(Number(s.ppi))) : "",
        hz: Number(s.refresh) > 0 ? String(Math.round(Number(s.refresh))) : ""
    };
}

// ---- ADR 0337: the screen's card.

// A rate as a key, to a hundredth (59.94), and in words, whole (60 Hz).
function rateKey(hz) {
    return Math.round(Number(hz) * 100) / 100;
}
function rateLabel(hz) {
    return Math.round(rateKey(hz)) + " Hz";
}

// A size by the name people use for it (Saman, 2026-12-27): 4K, 1440p,
// 1080p; 5K for 5120 × 2880; else its height and p.
function sizeName(w, h) {
    if (h === 2160)
        return "4K";
    if (w === 5120 && h === 2880)
        return "5K";
    return h + "p";
}

// The sizes worth offering, largest first, at most four: the native one
// and the smaller ones of its shape (within 2 %), each name once (the
// first, the largest, keeps it); every shape when the native size is not
// known. { key "WxH", label, native }.
function sizesOf(modes, native) {
    const all = [];
    const seen = {};
    for (const m of modes || []) {
        const key = m.width + "x" + m.height;
        if (seen[key])
            continue;
        seen[key] = true;
        all.push({ key: key, w: m.width, h: m.height });
    }
    all.sort((a, b) => b.w * b.h - a.w * a.h || b.w - a.w);
    const shape = native && native[1] > 0 ? native[0] / native[1] : 0;
    const names = {}, out = [];
    for (const z of all) {
        const nat = !!native && native[0] === z.w && native[1] === z.h;
        if (shape > 0 && !nat && (z.w > native[0] || Math.abs(z.w / z.h - shape) / shape > 0.02))
            continue;
        const label = sizeName(z.w, z.h);
        if (names[label])
            continue;
        names[label] = true;
        out.push({ key: z.key, label: label, native: nat });
        if (out.length === 4)
            break;
    }
    return out;
}

// The rates worth offering for a size, fastest first, at most three, one
// per whole Hz (59.95 and 60 are one: the faster stays).
function ratesOf(modes, key) {
    const byWhole = {};
    for (const m of modes || []) {
        if (m.width + "x" + m.height !== key)
            continue;
        const k = rateKey(m.refresh), r = Math.round(k);
        if (!(r in byWhole) || k > byWhole[r])
            byWhole[r] = k;
    }
    return Object.keys(byWhole).map(r => byWhole[r]).sort((a, b) => b - a).slice(0, 3);
}

// The mode for a size and a rate (0: the fastest the size offers), with
// the text size to show it at: `step` when that mode shows it sharp, else
// the sharp one nearest to it. Null when the screen has no such size.
// Returns { width, height, refresh, step }.
function modeFor(modes, key, hz, step) {
    const of = (modes || []).filter(m => m.width + "x" + m.height === key);
    if (of.length === 0)
        return null;
    let m = of[0];
    for (const x of of) {
        if (hz > 0 ? Math.abs(rateKey(x.refresh) - rateKey(hz)) < 0.011 : x.refresh > m.refresh)
            m = x;
    }
    if (hz > 0 && Math.abs(rateKey(m.refresh) - rateKey(hz)) >= 0.011)
        return null;
    const sharp = m.scales || [];
    let s = step;
    if (sharp.length > 0 && sharp.indexOf(step) < 0)
        s = sharp.reduce((a, b) => Math.abs(b - step) < Math.abs(a - step) ? b : a, sharp[0]);
    return { width: m.width, height: m.height, refresh: m.refresh, step: s };
}

// The line under the card's name: its size, rate and diagonal as it will
// be (the draft), "1440p · 120 Hz · 27 in".
function cardLine(s, d) {
    if (!s || !d)
        return "";
    const parts = [sizeName(d.w, d.h), rateLabel(d.refresh)];
    if (Number(s.inches) > 0)
        parts.push(inchText(s.inches) + " in");
    if (!d.enabled)
        return "Off";
    if (d.mirror)
        return "Showing a copy";
    return parts.join(" · ");
}
