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
    const q = (query || "").trim().toLowerCase();
    const t = title || "";
    if (q === "") return [[t, false]];
    const low = t.toLowerCase();
    let at = -1;
    const re = new RegExp("(^|[\\s\\-_.])" + q.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
    const w = re.exec(low);
    if (w) at = w.index + w[1].length;
    else at = low.indexOf(q);
    if (at >= 0) {
        const out = [];
        if (at > 0) out.push([t.slice(0, at), false]);
        out.push([t.slice(at, at + q.length), true]);
        if (at + q.length < t.length) out.push([t.slice(at + q.length), false]);
        return out;
    }
    const lit = [];
    let si = 0;
    for (const ch of q) {
        if (ch === " ") continue;
        const f = low.indexOf(ch, si);
        if (f < 0) return [[t, false]];
        lit.push(f);
        si = f + 1;
    }
    const out = [];
    for (let k = 0; k < t.length; k++) {
        const on = lit.indexOf(k) >= 0;
        if (out.length && out[out.length - 1][1] === on) out[out.length - 1][0] += t[k];
        else out.push([t[k], on]);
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
