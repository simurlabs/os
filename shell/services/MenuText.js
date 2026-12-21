.pragma library

// What the Simurvan menu shows (ADR 0217), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell: the sums it
// answers, the letters it lights in a match, the sections search results
// fall into, and the apps you use most.

// ---- A sum typed into the menu: 2+3*4, (1.5+2)^2, 15% of 80, 7 × 6.
// Digits, + - * / × ÷ ^ % ( ) and spaces only, at least one operator;
// read by a small parser, never evaluated as code. null when it is not
// a sum or has no finite answer.
function calc(text) {
    if (typeof text !== "string") return null;
    let s = text.trim().replace(/×/g, "*").replace(/÷/g, "/").replace(/,/g, "");
    // Persian and Arabic digits read as digits.
    s = s.replace(/[\u06F0-\u06F9]/g, c => String(c.charCodeAt(0) - 0x06F0))
         .replace(/[\u0660-\u0669]/g, c => String(c.charCodeAt(0) - 0x0660));
    // "15% of 80" is 15/100*80.
    s = s.replace(/(\d+(?:\.\d+)?)\s*%\s*of\s*/gi, "($1/100)*");
    if (s === "" || !/^[0-9.+\-*/^%()\s]+$/.test(s)) return null;
    if (!/\d/.test(s) || !/[+\-*/^%]/.test(s.replace(/^\s*-/, ""))) return null;
    let i = 0;
    const peek = () => { while (s[i] === " ") i++; return s[i]; };
    function num() {
        const c = peek();
        if (c === "(") {
            i++;
            const v = add();
            if (peek() !== ")") throw 0;
            i++;
            return v;
        }
        if (c === "-") { i++; return -num(); }
        if (c === "+") { i++; return num(); }
        const m = /^\d*\.?\d+|^\d+\./.exec(s.slice(i));
        if (!m) throw 0;
        i += m[0].length;
        return parseFloat(m[0]);
    }
    function pow() {
        const b = num();
        if (peek() === "^") { i++; return Math.pow(b, unary()); }
        return b;
    }
    function unary() {
        if (peek() === "-") { i++; return -unary(); }
        return pow();
    }
    function mul() {
        let v = unary();
        for (;;) {
            const c = peek();
            if (c === "*") { i++; v *= unary(); }
            else if (c === "/") { i++; v /= unary(); }
            else if (c === "%") { i++; v %= unary(); }
            else return v;
        }
    }
    function add() {
        let v = mul();
        for (;;) {
            const c = peek();
            if (c === "+") { i++; v += mul(); }
            else if (c === "-") { i++; v -= mul(); }
            else return v;
        }
    }
    try {
        const v = add();
        if (peek() !== undefined) return null;
        if (!isFinite(v)) return null;
        return v;
    } catch (e) {
        return null;
    }
}

// The answer as the menu writes it: at most 12 significant digits, no
// trailing zeros, thousands apart (1,234,567.5).
function calcText(v) {
    if (v === null || v === undefined || !isFinite(v)) return "";
    let t = Math.abs(v) >= 1e15 || (v !== 0 && Math.abs(v) < 1e-6)
        ? v.toExponential(6).replace(/\.?0+e/, "e")
        : String(parseFloat(v.toPrecision(12)));
    if (/e/.test(t)) return t;
    const neg = t.startsWith("-");
    if (neg) t = t.slice(1);
    const [whole, frac] = t.split(".");
    const grouped = whole.replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    return (neg ? "-" : "") + grouped + (frac ? "." + frac : "");
}
// What Enter copies: the plain number, no thousands commas.
function calcCopy(v) {
    return calcText(v).replace(/,/g, "");
}

// ---- The letters of a title the query matched, so the menu can light
// them: [[text, lit], ...] in order. A run at a word start or anywhere
// first; else the query's letters in order (ff in Firefox).
function marks(query, title) {
    // Compared as the search compares (ADR 0245): both folded, and each
    // folded letter kept with the place of the title's letter it came
    // from, so a title found by folding (the Arabic yeh and kaf, a letter
    // whose lower case is longer) is lit on its own letters.
    const q = fold(query || "").trim();
    const t = title || "";
    if (q === "") return [[t, false]];
    const m = foldMap(t);
    const low = m.s;
    const lit = {};
    let at = -1;
    const re = new RegExp("(^|[\\s\\-_.])" + q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
    const w = re.exec(low);
    if (w) at = w.index + w[1].length;
    else at = low.indexOf(q);
    if (at >= 0) {
        for (let k = at; k < at + q.length; k++) lit[m.at[k]] = true;
    } else {
        let si = 0;
        for (const ch of q) {
            if (ch === " ") continue;
            const f = low.indexOf(ch, si);
            if (f < 0) return [[t, false]];
            lit[m.at[f]] = true;
            si = f + 1;
        }
    }
    const out = [];
    for (let i = 0; i < t.length;) {
        const ch = String.fromCodePoint(t.codePointAt(i));
        const on = lit[i] === true;
        if (out.length && out[out.length - 1][1] === on) out[out.length - 1][0] += ch;
        else out.push([ch, on]);
        i += ch.length;
    }
    return out;
}
// The same as styled text for a Label (Text.StyledText takes <font> and
// <b>): lit letters in the accent colour, bold; everything escaped.
function esc(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}
function marked(query, title, colour) {
    return marks(query, title).map(p => p[1]
        ? "<font color=\"" + colour + "\"><b>" + esc(p[0]) + "</b></font>"
        : esc(p[0])).join("");
}

// ---- Search results in sections, in this order. Each kind belongs to
// one; a header row { kind: "Header", title } goes before each section
// that has rows, so the list reads Apps, Settings, Switches, Tools, System
// (ADR 0218: the session actions are part of System).
const sectionNames = ["Apps", "Settings", "Switches", "Tools", "System"];
function sectionOf(kind) {
    switch (kind) {
    case "App": return "Apps";
    case "Panel": case "Menu": case "Shell": return "Settings";
    case "Switch": return "Switches";
    case "Tool": return "Tools";
    case "Session": case "System": return "System";
    default: return "Settings";
    }
}
// The best hit stays first: its section leads, the others follow in the
// order above. Within a section the search's own order stays.
function sectioned(results) {
    if (!results || results.length === 0) return [];
    const by = {};
    for (const r of results) {
        const s = sectionOf(r.kind);
        (by[s] = by[s] || []).push(r);
    }
    const lead = sectionOf(results[0].kind);
    const order = [lead].concat(sectionNames.filter(n => n !== lead));
    const out = [];
    for (const s of order) {
        if (!by[s]) continue;
        out.push({ id: "header:" + s, kind: "Header", title: s, count: by[s].length });
        for (const r of by[s]) out.push(r);
    }
    return out;
}
// The next row that is not a header, from `from` going `step` (1 or -1);
// `from` itself when nothing further is selectable.
function nextRow(rows, from, step) {
    let k = from + step;
    while (k >= 0 && k < rows.length) {
        if (rows[k].kind !== "Header") return k;
        k += step;
    }
    return from;
}
function firstRow(rows) {
    for (let k = 0; k < rows.length; k++) if (rows[k].kind !== "Header") return k;
    return 0;
}

// ---- The apps used most, for the row at the top of the menu: by how
// often and how lately (the menu's own weighting), at most `n`, only
// apps still installed.
function frequent(apps, used, nowSeconds, n) {
    if (!apps || !used) return [];
    const weight = id => {
        const u = used[id];
        if (!u) return 0;
        const age = Math.max(0, (nowSeconds - u[1]) / 86400);
        return u[0] * (age < 1 ? 4 : age < 7 ? 2 : age < 30 ? 1 : 0.5);
    };
    return apps.filter(a => weight(a.id) > 0)
        .sort((a, b) => weight(b.id) - weight(a.id) || a.title.localeCompare(b.title))
        .slice(0, n);
}


// ---- The apps grid: where a key moves the selection in `cols` columns
// of `n` items. Left from the first column says "back" (-1).
function gridMove(index, n, cols, key) {
    if (n <= 0) return 0;
    const col = index % cols;
    switch (key) {
    case "left": return col === 0 ? -1 : index - 1;
    case "right": return Math.min(n - 1, index + 1);
    case "up": return index - cols >= 0 ? index - cols : index;
    case "down": return index + cols < n ? index + cols : (Math.floor(index / cols) < Math.floor((n - 1) / cols) ? n - 1 : index);
    default: return index;
    }
}

// ---- The search index (ADR 0245): every entry's words folded once, when
// the list changes, never on a key. Folding: lower case, the Arabic yeh and
// kaf read as the Persian ones, Persian and Arabic digits as digits, the
// zero-width non-joiner as a space, marks over letters dropped.
function fold(s) {
    if (s === null || s === undefined) return "";
    return String(s).toLowerCase()
        .replace(/[\u064A\u0649]/g, "\u06CC")
        .replace(/\u0643/g, "\u06A9")
        .replace(/[\u06F0-\u06F9]/g, c => String(c.charCodeAt(0) - 0x06F0))
        .replace(/[\u0660-\u0669]/g, c => String(c.charCodeAt(0) - 0x0660))
        .replace(/\u200C/g, " ")
        .replace(/[\u064B-\u065F\u0670]/g, "");
}
// The same folding with a map back: `s` is the folded title and `at[k]`
// the place in the title of the letter that folded letter k came from.
function foldMap(t) {
    let out = "";
    const at = [];
    const src = String(t === null || t === undefined ? "" : t);
    for (let i = 0; i < src.length;) {
        const ch = String.fromCodePoint(src.codePointAt(i));
        const f = fold(ch);
        for (let k = 0; k < f.length; k++) {
            out += f[k];
            at.push(i);
        }
        i += ch.length;
    }
    return { s: out, at: at };
}
// How large a row of `n` items can be in `room`: each `base` wide with
// `gap` between, scaled down (never under `least` of base) when the row
// would not fit; 1 when it fits.
function fit(room, base, n, gap, least) {
    if (n <= 0 || room <= 0) return 1;
    return Math.max(least, Math.min(1, (room - gap * (n - 1)) / (base * n)));
}
// One entry of the index: the item and its folded title and words.
function indexed(items) {
    const out = new Array(items ? items.length : 0);
    for (let k = 0; k < out.length; k++)
        out[k] = { it: items[k], t: fold(items[k].title), w: fold(items[k].words) };
    return out;
}
// How well `q` (folded) matches `s` (folded): 0 for no match. Whole-word
// starts and a match at the very start count most; letters in order with
// gaps still match (ff finds Firefox).
function score(q, s) {
    if (q === "") return 1;
    if (!s) return 0;
    const at = s.indexOf(q);
    if (at === 0) return 100 - Math.min(s.length, 40) * 0.1;
    if (at > 0) return (/[\s\-_.]/.test(s[at - 1]) ? 80 : 55) - at * 0.2;
    let si = 0, run = 0, best = 0, gaps = 0;
    for (let qi = 0; qi < q.length; qi++) {
        const found = s.indexOf(q[qi], si);
        if (found < 0) return 0;
        if (found === si) { run++; best = Math.max(best, run); } else { run = 1; gaps += found - si; }
        si = found + 1;
    }
    return Math.max(1, 30 + best * 3 - gaps * 0.5);
}
// How much use lifts an entry: how often, weighted by how lately.
function frecency(u, nowSeconds) {
    if (!u) return 0;
    const ageDays = Math.max(0, (nowSeconds - u[1]) / 86400);
    return u[0] * (ageDays < 1 ? 4 : ageDays < 7 ? 2 : ageDays < 30 ? 1 : 0.5);
}
// The search itself over an index: the best `limit` items for `query`.
// Letters scattered far apart do not crowd out real matches (ADR 0217):
// once something matches well, a hit scoring under 45% of the best is
// left out.
function rank(index, query, used, nowSeconds, limit) {
    const q = fold(query).trim();
    if (q === "" || !index) return [];
    const scored = [];
    let best = 0;
    for (let k = 0; k < index.length; k++) {
        const e = index[k];
        const t = score(q, e.t);
        const w = score(q, e.w) * 0.6;
        const s = t > w ? t : w;
        if (s <= 0) continue;
        if (s > best) best = s;
        scored.push([s + Math.min(20, frecency(used ? used[e.it.id] : null, nowSeconds) * 2), e.it, s]);
    }
    const kept = scored.filter(x => !(x[2] < best * 0.45));
    kept.sort((a, b) => b[0] - a[0] || a[1].title.localeCompare(b[1].title));
    return kept.slice(0, limit).map(x => x[1]);
}

// ---- The menu's greeting (ADR 0245), by the hour of the day.
function greeting(hour) {
    if (hour >= 5 && hour < 12) return "Good morning";
    if (hour >= 12 && hour < 17) return "Good afternoon";
    if (hour >= 17 && hour < 22) return "Good evening";
    return "Good night";
}

// ---- The menu's tabs (ADR 0245): each of actions.json's groups lives in
// exactly one tab. The tab a group opens in, "" when none holds it.
const tabs = [
    { id: "apps", title: "Apps", icon: "layout-grid", groups: ["apps"] },
    { id: "settings", title: "Settings", icon: "settings", groups: ["setup", "style", "projects", "update"] },
    { id: "switches", title: "Switches", icon: "toggle", groups: ["switches", "tools"] },
    { id: "install", title: "Install", icon: "download", groups: ["install"] },
    { id: "power", title: "Power", icon: "power", groups: ["system"] }
];
function tabOf(group) {
    for (const t of tabs) if (t.groups.indexOf(group) >= 0) return t.id;
    return "";
}
// The rows a tab lists: each of its groups as a section (a header, then
// its items), in the tab's order. `inGroup(group)` gives a group's items,
// `titleOf(group)` its name.
function tabRows(tab, inGroup, titleOf) {
    const t = tabs.find(x => x.id === tab);
    if (!t) return [];
    const out = [];
    for (const g of t.groups) {
        const items = inGroup(g);
        if (!items.length) continue;
        if (t.groups.length > 1) out.push({ id: "header:" + g, kind: "Header", title: titleOf(g), count: items.length });
        for (const it of items) out.push(it);
    }
    return out;
}
// Moving through the home view's two rows (the apps used most, then the
// live tiles): flat indexes, `a` items in the first row, `b` in the
// second. Up and Down go to the nearest item of the other row.
function homeMove(index, a, b, key) {
    const n = a + b;
    if (n <= 0) return 0;
    const inA = index < a;
    switch (key) {
    case "left": return Math.max(inA ? 0 : a, index - 1);
    case "right": return Math.min(inA ? a - 1 : n - 1, index + 1);
    case "up":
        if (inA || a === 0) return index;
        return Math.min(a - 1, Math.round((index - a + 0.5) * a / b - 0.5));
    case "down":
        if (!inA || b === 0) return index;
        return a + Math.min(b - 1, Math.round((index + 0.5) * b / a - 0.5));
    default: return index;
    }
}
// How many rows of a result list are entries: not section names, not a sum.
function found(rows) {
    let n = 0;
    if (rows) for (const r of rows) if (r.kind !== "Header" && r.kind !== "Calc") n++;
    return n;
}
// A theme's name as the menu writes it: sunset → Sunset.
function themeName(name) {
    if (!name) return "";
    return String(name).charAt(0).toUpperCase() + String(name).slice(1);
}

// ---- Every part of the menu by keyboard (ADR 0255). The menu has three
// places the keys can be: the search field ("search"), what is under it
// ("body": the home's tiles, the app grid, a tab's rows or what was
// found) and the strip of tabs ("rail"). Tab walks them in that order and
// Shift+Tab back; typing always goes to the search field.
const zones = ["search", "body", "rail"];
function zoneStep(zone, step) {
    const i = zones.indexOf(zone);
    const n = zones.length;
    return zones[((i < 0 ? 0 : i) + step + n) % n];
}
// An arrow key as the screen draws it: in a right-to-left menu the rows
// are mirrored, so Left moves to the next item and Right to the one
// before (the start edge, where the tabs are, is on the right). The
// answer is logical: "left" is always toward the start edge.
function screenArrow(key, rtl) {
    if (!rtl) return key;
    return key === "left" ? "right" : key === "right" ? "left" : key;
}
// The tab strip is a column: Up and Down move, never past either end;
// Home and End go to the first and the last.
function railMove(at, n, key) {
    if (n <= 0) return 0;
    const i = Math.max(0, Math.min(n - 1, at));
    switch (key) {
    case "up": return Math.max(0, i - 1);
    case "down": return Math.min(n - 1, i + 1);
    case "home": return 0;
    case "end": return n - 1;
    default: return i;
    }
}
// On the home, the arrow toward the start edge from the first tile of
// either row goes to the tabs; elsewhere it moves over the tiles.
function homeAtStart(index, a) {
    return index === 0 || index === a;
}
// What a key does in the menu (not on a page inside it), as one step:
//   { zone }        move to that place;
//   { rail }        choose that tab in the strip (keys stay there);
//   { pick }        open that tab, keys go to its rows;
//   { activate }    open the chosen entry (as Enter does);
//   null            not the menu's: the field or the view takes it.
// `key` is "tab", "backtab", "left", "right", "up", "down", "home",
// "end", "enter", "space" or "escape" (arrows already as the screen draws
// them, screenArrow); `s` is { zone, rail, tabs, atStart }: atStart when
// the body's choice sits at its start edge (a list always does: it has
// no columns).
function zoneKey(key, s) {
    const zone = s.zone;
    if (key === "tab") return { zone: zoneStep(zone, 1) };
    if (key === "backtab") return { zone: zoneStep(zone, -1) };
    if (zone === "rail") {
        if (key === "up" || key === "down" || key === "home" || key === "end")
            return { rail: railMove(s.rail, s.tabs, key) };
        if (key === "enter" || key === "space") return { pick: railMove(s.rail, s.tabs, "") };
        if (key === "right") return { zone: "body" };
        if (key === "escape") return { zone: "search" };
        return null;
    }
    if (zone === "body") {
        if (key === "space") return { activate: true };
        if (key === "left" && s.atStart) return { zone: "rail" };
        return null;
    }
    return null;
}
// Who answers a key in the menu (ADR 0255), the first that wants it:
//   1. the Sound tile's slider: Left, Right and Space while the rows have
//      the keys ({ owner: "slider" });
//   2. a page open inside the card, from the strip: Tab, Shift+Tab, Esc
//      and the arrow toward the page go back into it ({ owner: "zone" });
//   3. the walk between the menu's places, never with Ctrl or Alt
//      (zoneKey; { owner: "zone", act });
//   4. the search field: a key that types, or Backspace on the strip
//      ({ owner: "type", closePage }: a page open behind the strip closes
//      first, so the words are searched);
//   5. the view under the search ({ owner: "view" }).
// `s` is zoneKey's state plus { name, page, types, erases, slider, ctrl,
// alt }: `name` as the screen draws it (screenArrow), `page` when a page
// is open inside the card, `types` for a key that types, `erases` for
// Backspace.
function keyOwner(s) {
    const rail = s.zone === "rail";
    if (s.slider) return { owner: "slider" };
    if (rail && s.page && (s.name === "tab" || s.name === "backtab" || s.name === "escape" || s.name === "right"))
        return { owner: "zone", act: { zone: "search" } };
    if (!s.ctrl && !s.alt) {
        const act = zoneKey(s.name, s);
        if (act !== null) return { owner: "zone", act: act };
    }
    if (s.types || (rail && s.erases)) return { owner: "type", closePage: rail && !!s.page };
    return { owner: "view" };
}
// The keys inside the menu and the pages inside its card (ADR 0255): the
// one list the Keys panel shows as its group "Inside the menu" (SUPER+/,
// KeysLogic.sheet) and docs/KEYBINDINGS.md writes out.
// tests/shell_keys_test.sh fails when the menu answers a key that is not
// here, or the document differs. A key is written as actions.json writes
// one: modifiers first, arrows as drawn.
var keys = [
    { key: ["Tab"], title: "Next place: search, rows, tabs" },
    { key: ["SHIFT", "Tab"], title: "The place before" },
    { key: ["CTRL", "Tab"], title: "Next tab, from a page too" },
    { key: ["CTRL", "SHIFT", "Tab"], title: "The tab before" },
    { key: ["←↑↓→"], title: "Move, the way it is drawn" },
    { key: ["CTRL", "J"], title: "Next tile or row" },
    { key: ["CTRL", "K"], title: "Tile or row before" },
    { key: ["Page Down"], title: "Eight rows down" },
    { key: ["Page Up"], title: "Eight rows up" },
    { key: ["Home"], title: "In the tabs, the first" },
    { key: ["End"], title: "In the tabs, the last" },
    { key: ["Enter"], title: "Open the one chosen" },
    { key: ["Space"], title: "Open; on the Sound tile, mute" },
    { key: ["←→"], title: "Sound tile: the volume" },
    { key: ["ALT", "1–6"], title: "An app used most" },
    { key: ["Backspace"], title: "Erase; with no words, back" },
    { key: ["Esc"], title: "Clear, back, then close" },
    { key: ["←→"], title: "Install: section before, after" },
    { key: ["Space"], title: "Install: add or remove the one chosen" },
    { key: ["Enter"], title: "Install: in its sheet, go ahead" },
    { key: ["Enter"], title: "Default apps: a kind's apps, then use one" },
    { key: ["J"], title: "Keyboard, Default apps: the next row, as ↓" },
    { key: ["K"], title: "Keyboard, Default apps: the row before, as ↑" },
    { key: ["Delete"], title: "Keyboard: remove, press twice" },
    { key: ["ALT", "↑↓"], title: "Keyboard: move a layout" }
];
