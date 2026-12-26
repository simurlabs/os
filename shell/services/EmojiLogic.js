.pragma library

// The Emoji tab's pure part (ADR 0330): searching, the grid's rows, moving
// in it, the skin tone and what was used lately. tests/
// shell_emoji_test.sh runs it with node.

var RECENT = 24;   // used lately, kept
var FOUND = 120;   // found for one search, at most

// Words compared as people type them: lower case, accents and Arabic
// vowel marks gone, the Arabic and Persian forms of one letter one letter
// (yeh, kaf, heh, alef), the half space a space. The heh with yeh above
// is made heh before the letters are taken apart, which would make it
// another letter (review on #389).
function fold(s) {
    return String(s === null || s === undefined ? "" : s).replace(/\u06c0/g, "\u0647").toLowerCase().normalize("NFD")
        .replace(/[\u0300-\u036f\u064b-\u065f\u0670\u0640]/g, "")
        .replace(/[\u064a\u0649]/g, "\u06cc").replace(/\u0643/g, "\u06a9")
        .replace(/\u0629/g, "\u0647").replace(/[\u0622\u0623\u0625]/g, "\u0627")
        .replace(/\u200c/g, " ").replace(/\s+/g, " ").trim();
}

// The index `simurvan emoji index` gives, ready to search: each emoji with
// its words folded once.
function prepare(index) {
    const list = (index && index.emoji) || [];
    return list.map(x => ({ e: x.e, g: x.g, n: x.n, v: x.v || null, k: x.k || [], nf: fold(x.n), kf: (x.k || []).map(fold) }));
}

// How well `q` (folded) fits the words `w` (folded): 0 not at all, higher
// better. The whole word, then a word's start, then anywhere.
function fit(w, q) {
    if (w === q) return 4;
    if (w.startsWith(q)) return 3;
    if (w.indexOf(" " + q) >= 0) return 2;
    if (q.length >= 3 && w.indexOf(q) >= 0) return 1;
    return 0;
}

// A fit as a score, the name's above a keyword's at each step (ADR 0330:
// the whole name, the name's start, then a whole keyword, a keyword's
// start, then a word's start in the name, in a keyword, then anywhere).
var NAME_SCORE = [0, 2, 4, 7, 8];
var WORD_SCORE = [0, 1, 3, 5, 6];

// The emoji for `query`, best first, each { item, word }: `word` is the
// word it was found by when that is not its name (a word in your own
// language, or a keyword), so the page can say why it is here.
function search(items, query, limit) {
    const q = fold(query);
    if (q === "") return [];
    const out = [];
    for (let i = 0; i < items.length; i++) {
        const it = items[i];
        let best = NAME_SCORE[fit(it.nf, q)];
        let word = "";
        for (let j = 0; j < it.kf.length; j++) {
            const s = WORD_SCORE[fit(it.kf[j], q)];
            if (s > best) {
                best = s;
                word = it.k[j];
            }
        }
        if (best > 0) out.push({ item: it, word: word, s: best, i: i });
    }
    // Best first; equals in Unicode's order.
    out.sort((a, b) => b.s - a.s || a.i - b.i);
    return out.slice(0, limit === undefined ? FOUND : limit).map(x => ({ item: x.item, word: x.word }));
}

// The emoji drawn in `tone` (0 is none, 1 to 5 light to dark) when it has
// tones.
function shown(item, tone) {
    return item && item.v && tone >= 1 && tone <= 5 ? item.v[tone - 1] : (item ? item.e : "");
}

// The grid as rows: a head ({ head, g }) before each part, then rows of
// `cols` cells ({ cells: [{ item, word }] }). Searching, one part of what
// was found; else used lately (when any), then every group. `starts` is
// the row of each group's head, for the strip.
function rows(items, groups, recent, query, cols) {
    const out = [];
    const starts = {};
    const part = (head, g, cells) => {
        if (cells.length === 0) return;
        if (g !== undefined) starts[g] = out.length;
        out.push({ head: head, g: g === undefined ? -1 : g });
        for (let i = 0; i < cells.length; i += cols) out.push({ cells: cells.slice(i, i + cols) });
    };
    if (fold(query) !== "") {
        const found = search(items, query);
        part(found.length + " found", undefined, found);
        return { rows: out, starts: starts, found: found.length };
    }
    const byE = {};
    for (const it of items) byE[it.e] = it;
    part("Used lately", "recent", (recent || []).map(e => byE[e]).filter(it => !!it).map(it => ({ item: it, word: "" })));
    const per = groups.map(() => []);
    for (const it of items) if (per[it.g]) per[it.g].push({ item: it, word: "" });
    for (let g = 0; g < groups.length; g++) part(groups[g].name, g, per[g]);
    return { rows: out, starts: starts, found: -1 };
}

// The first cell from row `r` on (or back, with step -1): { row, col }, or
// null when there is none.
function firstCell(list, r, step) {
    for (let i = r; i >= 0 && i < list.length; i += step)
        if (list[i].cells) return { row: i, col: 0 };
    return null;
}

// One move in the grid from `at` ({ row, col }): dx along the row (on to
// the next row at its end), dy rows of cells up or down, keeping the
// column as far as the row reaches. Heads are passed over.
function step(list, at, dx, dy) {
    if (!at || !list[at.row] || !list[at.row].cells) return firstCell(list, 0, 1);
    let row = at.row;
    let col = at.col;
    if (dx !== 0) {
        col += dx;
        if (col < 0) {
            const prev = cellRow(list, row - 1, -1);
            if (prev < 0) return at;
            return { row: prev, col: list[prev].cells.length - 1 };
        }
        if (col >= list[row].cells.length) {
            const next = cellRow(list, row + 1, 1);
            if (next < 0) return at;
            return { row: next, col: 0 };
        }
        return { row: row, col: col };
    }
    for (let n = 0; n < Math.abs(dy); n++) {
        const r = cellRow(list, row + Math.sign(dy), Math.sign(dy));
        if (r < 0) break;
        row = r;
    }
    return { row: row, col: Math.min(col, list[row].cells.length - 1) };
}
function cellRow(list, from, dir) {
    for (let i = from; i >= 0 && i < list.length; i += dir)
        if (list[i].cells) return i;
    return -1;
}

// The emoji chosen before the rows changed (`item`), found again in the
// new rows: { row, col }, the one nearest the row it was on (an emoji is
// both used lately and in its group), or null when it is no longer there.
function keep(list, item, near) {
    if (!item) return null;
    let found = null;
    for (let r = 0; r < list.length; r++) {
        const cells = list[r].cells;
        if (!cells) continue;
        for (let c = 0; c < cells.length; c++)
            if (cells[c].item && cells[c].item.e === item.e && (!found || Math.abs(r - near) < Math.abs(found.row - near)))
                found = { row: r, col: c };
    }
    return found;
}

// The keyboard layouts the index is read for: as one string, the same for
// the same layouts, and as `simurvan emoji index`'s arguments.
function layoutKey(layouts) {
    return (layouts || []).filter(l => l && l.layout).map(l => l.layout).join(",");
}
function layoutArgs(layouts) {
    return (layouts || []).filter(l => l && l.layout).reduce((a, l) => a.concat(["--layout", l.layout]), []);
}
// The layouts changed to `key`; the last read was for `readFor`: "" when
// nothing is to be done (the same layouts, or the page never opened),
// "after" to read again once the read running ends, "now" to read again.
function onLayouts(readFor, key, running, wanted) {
    if (key === readFor) return "";
    if (running) return "after";
    return wanted ? "now" : "";
}

// Used lately or a tone chosen before the state file was read, each
// { use: e } or { tone: t }, made again on top of what the file kept.
function replay(state, changes) {
    let s = { recent: state.recent || [], tone: state.tone || 0 };
    for (const c of changes || []) s = change(s, c);
    return s;
}
function change(state, c) {
    if (c.use !== undefined) return { recent: used(state.recent, c.use), tone: state.tone };
    if (c.tone !== undefined) return { recent: state.recent, tone: c.tone };
    return state;
}

// Used lately: `e` (the emoji itself, never a tone of it) first, once.
function used(recent, e) {
    return [e].concat((recent || []).filter(x => x !== e)).slice(0, RECENT);
}

// The state file: { recent, tone }.
function toFile(recent, tone) {
    return JSON.stringify({ recent: recent, tone: tone });
}
function fromFile(text) {
    let v = null;
    try {
        v = JSON.parse(text);
    } catch (e) {
        v = null;
    }
    const recent = v && Array.isArray(v.recent) ? v.recent.filter(x => typeof x === "string" && x !== "").slice(0, RECENT) : [];
    const t = v ? Number(v.tone) : 0;
    return { recent: recent, tone: t >= 0 && t <= 5 && Math.floor(t) === t ? t : 0 };
}

// Each group shown by the emoji people know it by; a group Unicode adds
// later by its own first emoji.
var GROUP_ICONS = { "Smileys & Emotion": "\u{1F600}", "People & Body": "\u{1F44B}", "Animals & Nature": "\u{1F43B}", "Food & Drink": "\u{1F34E}", "Travel & Places": "\u{1F697}", "Activities": "\u26BD", "Objects": "\u{1F4A1}", "Symbols": "\u2764\uFE0F", "Flags": "\u{1F3C1}" };
function groupIcon(g) {
    return g ? GROUP_ICONS[g.name] || g.icon : "";
}

// A name as a title: its first letter up ("thumbs up" -> "Thumbs up").
function title(n) {
    const s = String(n || "");
    return s.charAt(0).toLocaleUpperCase() + s.slice(1);
}
