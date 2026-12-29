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

// ---- The search index (ADR 0245, 0303): every entry's words folded once,
// when the list changes, never on a key. Folding (one rule, written again
// in crates/simurvan-cli/src/menu_keys.rs; tests/menu_search_test.sh holds
// the two to each other): compatibility forms decomposed, lower case, the
// optional marks over letters dropped (accents, Hebrew points, Arabic
// vowel marks; never a vowel sign that is part of its letter), composed
// again, the letters people type for one another as one (the Arabic and
// Persian yeh and kaf, alef with or without hamza, teh marbuta and heh,
// Hebrew final forms, the Greek final sigma), every script's digits as
// ASCII digits, the zero-width non-joiner as a space, tatweel gone.
const optionalMarks = /[\u0300-\u036F\u0483-\u0489\u0591-\u05BD\u05BF\u05C1\u05C2\u05C4\u05C5\u05C7\u0610-\u061A\u064B-\u065F\u0670\u06D6-\u06DC\u06DF-\u06E4\u06E7\u06E8\u06EA-\u06ED\u0730-\u074A\u1AB0-\u1AFF\u1DC0-\u1DFF\u20D0-\u20FF\uFE20-\uFE2F]/g;
// The zero of every run of ten decimal digits (Unicode 17, category Nd)
// that NFKD leaves alone; the other digits (full width, mathematical,
// segmented) are already ASCII after NFKD. tests/menu_search_test.sh holds
// this table to Unicode and to DIGIT_ZEROS in menu_keys.rs.
const digitZeros = [0x0660, 0x06F0, 0x07C0, 0x0966, 0x09E6, 0x0A66, 0x0AE6, 0x0B66, 0x0BE6, 0x0C66, 0x0CE6, 0x0D66,
    0x0DE6, 0x0E50, 0x0ED0, 0x0F20, 0x1040, 0x1090, 0x17E0, 0x1810, 0x1946, 0x19D0, 0x1A80, 0x1A90,
    0x1B50, 0x1BB0, 0x1C40, 0x1C50, 0xA620, 0xA8D0, 0xA900, 0xA9D0, 0xA9F0, 0xAA50, 0xABF0, 0x104A0,
    0x10D30, 0x10D40, 0x11066, 0x110F0, 0x11136, 0x111D0, 0x112F0, 0x11450, 0x114D0, 0x11650, 0x116C0, 0x116D0,
    0x116DA, 0x11730, 0x118E0, 0x11950, 0x11BF0, 0x11C50, 0x11D50, 0x11DA0, 0x11DE0, 0x11F50, 0x16130, 0x16A60,
    0x16AC0, 0x16B50, 0x16D70, 0x1E140, 0x1E2F0, 0x1E4F0, 0x1E5F1, 0x1E950];
const oneLetter = { "\u064A": "\u06CC", "\u0649": "\u06CC", "\u0626": "\u06CC", "\u0643": "\u06A9", "\u0629": "\u0647",
    "\u06C0": "\u0647", "\u0623": "\u0627", "\u0625": "\u0627", "\u0622": "\u0627", "\u0671": "\u0627", "\u0624": "\u0648",
    "\u05DA": "\u05DB", "\u05DD": "\u05DE", "\u05DF": "\u05E0", "\u05E3": "\u05E4", "\u05E5": "\u05E6", "\u03C2": "\u03C3",
    "\u200C": " ", "\u200D": " ", "\u0640": "" };
const canNormalize = typeof "".normalize === "function";
function foldChar(c) {
    const o = oneLetter[c];
    if (o !== undefined) return o;
    const u = c.codePointAt(0);
    if (u >= 0x0660) {
        for (let k = 0; k < digitZeros.length; k++)
            if (u >= digitZeros[k] && u < digitZeros[k] + 10) return String(u - digitZeros[k]);
    }
    return c;
}
function fold(s) {
    if (s === null || s === undefined) return "";
    let t = String(s);
    if (canNormalize) t = t.normalize("NFKD");
    t = t.toLowerCase().replace(optionalMarks, "");
    if (canNormalize) t = t.normalize("NFC");
    if (/^[\u0000-\u007F]*$/.test(t)) return t;
    // By whole code points, so a letter past U+FFFF is never split in two.
    let out = "";
    for (const c of t) out += c.charCodeAt(0) < 0x80 ? c : foldChar(c);
    return out;
}
// A word's sound in Latin letters: its consonants, the first letter kept,
// an opening vowel as "a" whichever it is ("firefox", "fayrfaks" and
// "faierfox" are all "frfks"; "obsidian" and "absydyn" are "absdn").
// The same rule as menu_keys.rs.
function skeleton(latin) {
    // A mark a letter reads as (the Hebrew alef's ') is not a break.
    const words = String(latin).replace(/['`]/g, "").split(/[^a-z0-9]+/);
    const out = [];
    for (let k = 0; k < words.length; k++) {
        if (words[k] === "") continue;
        const w = words[k].replace(/ph/g, "f").replace(/ck/g, "k").replace(/x/g, "ks").replace(/[qc]/g, "k").replace(/v/g, "b").replace(/z/g, "s");
        let o = "";
        for (let i = 0; i < w.length; i++) {
            const c = w[i];
            if (i > 0 && "aeiouywh".indexOf(c) >= 0) continue;
            if (o.length > 0 && o[o.length - 1] === c) continue;
            // An opening vowel is kept as "a", whichever vowel it is.
            o += i === 0 && "aeiou".indexOf(c) >= 0 ? "a" : c;
        }
        out.push(o);
    }
    return out.join(" ");
}
// Folded text in Latin letters, by the table menu_keys.rs wrote (every
// letter of every keyboard layout and of every app's names); a letter it
// does not hold stays.
// A letter with no Latin letters of its own opening a word is its vowel,
// as menu_keys.rs reads names (the alef opening the Persian spelling of obsidian is "a").
function latinOf(q, table) {
    if (!table || /^[\u0000-\u007F]*$/.test(q)) return q;
    let out = "";
    let start = true;
    for (const c of q) {
        const l = table[c] !== undefined ? table[c] : c;
        out += start && !/[a-z0-9]/.test(l) && l !== c ? "a" : l;
        start = /[\s\-_.,]/.test(c);
    }
    return out;
}
// What was typed (lower case, not folded: waw with hamza, U+0624, and waw, U+0648, are two keys), read as
// the keys that were pressed (ADR 0303): each keyboard layout's letters
// back to the Latin key they are on. Every different reading once, with
// the first layout that gives it.
// The user's own layouts are tried first, so the reading is said as theirs
// (Russian and Macedonian put т on the same key).
function onKeys(q, layouts, mine) {
    const out = [];
    if (!layouts || /^[\u0000-\u007F]*$/.test(q)) return out;
    const seen = {};
    const own = (mine || []).filter(n => layouts[n] !== undefined);
    for (const name of own.concat(Object.keys(layouts).filter(n => own.indexOf(n) < 0))) {
        const m = layouts[name];
        let r = "";
        let whole = true;
        for (const c of q) {
            if (c.charCodeAt(0) < 0x80) { r += c; continue; }
            const k = m[c];
            if (k === undefined) { whole = false; break; }
            r += k.toLowerCase();
        }
        if (whole && !seen[r]) { seen[r] = true; out.push([r, name]); }
    }
    return out;
}
// ADR 0306: the entries whose result row is the setting itself, and how:
// a slider, a switch or a choice; what it sets; the panel Shift+Enter
// opens (a name Ui.open takes, or null for a setting with no panel); a
// slider's floor in percent (brightness stops at the backlight's own
// floor, crates/simurvan-status backlight::FLOOR). null for the rest.
const controls = {
    "panel:display": { kind: "slider", what: "brightness", label: "Brightness", min: 5, panel: "display" },
    "panel:sound": { kind: "slider", what: "volume", label: "Volume", min: 0, panel: "sound" },
    "panel:wifi": { kind: "toggle", what: "wifi", label: "Wi-Fi", panel: "wifi" },
    "panel:bluetooth": { kind: "toggle", what: "bluetooth", label: "Bluetooth", panel: "bluetooth" },
    "toggle:dnd": { kind: "toggle", what: "dnd", label: "Do not disturb", panel: "notifications" },
    "toggle:night": { kind: "toggle", what: "night", label: "Night light", panel: "display" },
    "toggle:awake": { kind: "toggle", what: "awake", label: "Keep awake", panel: null },
    "toggle:mic": { kind: "toggle", what: "mic", label: "Microphone mute", panel: "sound" },
    // ADR 0371: Appearance's two switches; no panel (Appearance is a page).
    "toggle:glass": { kind: "toggle", what: "glass", label: "Glass", panel: null },
    "toggle:rounded": { kind: "toggle", what: "rounded", label: "Rounded corners", panel: null },
    "shell:powermode": { kind: "choice", what: "profile", label: "Power mode", panel: "battery" }
};
function controlOf(id) {
    return controls[id] || null;
}
// Whether this machine has the setting a control moves, so no row offers
// a control it cannot move (ADR 0306). `facts` is what LiveSettings reads:
// { level (a slider's value or null), chosen (the power mode or null),
// wifi (Status.wifi: null with no Wi-Fi device), adapter (the Bluetooth
// adapter or null), mic (a microphone to mute), glass (the desktop can
// blur: Appearance.glassHere, ADR 0371) }.
function controlAvailable(c, facts) {
    if (!c) return false;
    const f = facts || {};
    if (c.kind === "slider") return f.level !== null && f.level !== undefined;
    if (c.kind === "choice") return f.chosen !== null && f.chosen !== undefined;
    if (c.what === "wifi") return f.wifi !== null && f.wifi !== undefined;
    if (c.what === "bluetooth") return f.adapter !== null && f.adapter !== undefined;
    if (c.what === "mic") return f.mic === true;
    if (c.what === "glass") return f.glass === true;
    return true;
}
// Whether a tap on a search row works the row's own action: not when it
// lands on the row's live control (ADR 0306), which a passive tap handler
// on the row also sees. (x, y) is the tap in the control's coordinates,
// (w, h) its size.
function rowTapActs(controlShown, x, y, w, h) {
    return !(controlShown && x >= 0 && y >= 0 && x < w && y < h);
}
// One step of a control found (Left or Right on its row): a slider by 5
// whole points, held between its floor (`min`) and full; a choice by one
// of the options this machine has, never round the end. null when there
// is nothing to step.
function controlStep(c, value, dir, options) {
    if (!c || value === null || value === undefined) return null;
    if (c.kind === "slider") {
        return Math.max(c.min || 0, Math.min(100, Math.round(value * 100) + dir * 5)) / 100;
    }
    if (c.kind === "choice") {
        const i = (options || []).indexOf(value);
        if (i < 0 || i + dir < 0 || i + dir >= options.length) return null;
        return options[i + dir];
    }
    return null;
}
// What a key does on the row of a control found, asked before the walk
// between the menu's places (ADR 0306):
//   Left, Right: step a slider (drawn left to right in every language) or
//     a choice (as drawn: mirrored right to left), from the rows, or from
//     the search field only with the caret at the end of the words and
//     nothing selected, so the arrows still edit them; never with Shift,
//     which selects text in the field (and steps nothing on the rows);
//   Enter: flips a switch; Shift+Enter opens the setting's panel by its
//     name, never the entry's own action (which flips a switch);
//   Space: flips a switch on the rows (in the search field it types).
// { step: 1 | -1 }, { flip: true }, { open: panel }, {} (taken, nothing
// to do: Shift+Enter on a setting with no panel), or null for the rest.
// `s` is { control, name (keyName, not mirrored), shift, zone,
// caretAtEnd, selected (text selected in the field), rtl }.
function controlKey(s) {
    const c = s.control;
    if (!c) return null;
    if (s.name === "enter") {
        if (s.shift) return c.panel ? { open: c.panel } : {};
        return c.kind === "toggle" ? { flip: true } : null;
    }
    if (s.name === "space")
        return c.kind === "toggle" && s.zone === "body" ? { flip: true } : null;
    if ((s.name === "left" || s.name === "right") && c.kind !== "toggle" && !s.shift && (s.zone === "body" || (s.caretAtEnd && !s.selected))) {
        const right = c.kind === "choice" ? screenArrow(s.name, s.rtl) === "right" : s.name === "right";
        return { step: right ? 1 : -1 };
    }
    return null;
}
// ---- ADR 0311: a setting in plain words ("brightness 40", "wifi off",
// "turn the volume up", "mute", "power saver"), read offline by a fixed
// grammar, never guessed. The words fold first (case, accents, every
// script's digits); each word must then be one of four things, else it is
// no command and the menu searches as before:
//   a setting's name (the longest name that fits: "night light" before
//     "night"), at most one;
//   a value: a number 0..100 (with or without %), on, off, up, down, max,
//     min, mute, unmute, or a power mode's name, at most one;
//   "%" right after the number;
//   a word that says nothing (set, turn, switch, the, to, my).
// A value names its setting by itself only where nothing else could be
// meant: mute and unmute (the volume), "power saver". A setting this
// machine does not have, or a value it does not take (brightness on, wifi
// 40, a number over 100, a power mode not offered), is no command. The
// brightness never goes under its floor: "brightness 0" is its floor, and
// the row says so.
const commandNames = [
    ["brightness", "panel:display"], ["backlight", "panel:display"], ["screen", "panel:display"],
    ["volume", "panel:sound"], ["vol", "panel:sound"], ["sound", "panel:sound"], ["speaker", "panel:sound"],
    ["wifi", "panel:wifi"], ["wi fi", "panel:wifi"], ["wlan", "panel:wifi"], ["wireless", "panel:wifi"],
    ["bluetooth", "panel:bluetooth"], ["bt", "panel:bluetooth"],
    ["do not disturb", "toggle:dnd"], ["dnd", "toggle:dnd"],
    ["night light", "toggle:night"], ["nightlight", "toggle:night"], ["night", "toggle:night"],
    ["keep awake", "toggle:awake"], ["awake", "toggle:awake"],
    ["microphone", "toggle:mic"], ["mic", "toggle:mic"],
    ["glass", "toggle:glass"], ["blur", "toggle:glass"], ["frosted glass", "toggle:glass"],
    ["rounded corners", "toggle:rounded"], ["round corners", "toggle:rounded"], ["rounded", "toggle:rounded"],
    ["power mode", "shell:powermode"], ["power profile", "shell:powermode"], ["power", "shell:powermode"]
];
const commandValues = [
    ["on", { on: true }], ["enable", { on: true }], ["off", { on: false }], ["disable", { on: false }],
    ["up", { by: 1 }], ["down", { by: -1 }], ["max", { to: "max" }], ["full", { to: "max" }], ["min", { to: "min" }],
    ["mute", { mute: true }], ["unmute", { mute: false }],
    ["power saver", { mode: "power-saver", alone: true }], ["saver", { mode: "power-saver" }],
    ["balanced", { mode: "balanced" }], ["performance", { mode: "performance" }]
];
const commandIdle = ["set", "turn", "switch", "the", "to", "my"];
// The words, folded, each a name, a value, a number, "%" or idle, or null
// when one is none of these. Longest phrase first at each place.
function commandWords(text) {
    // A hyphen or underscore joins two letters of a name ("wi-fi" is "wi
    // fi") and nothing else: "-100" keeps its sign, so it is no number the
    // grammar takes (Greptile on #368: "volume -100" was 100%).
    const w = fold(text).replace(/%/g, " % ").replace(/([a-z])[-_](?=[a-z])/g, "$1 ").trim().split(/\s+/).filter(x => x !== "");
    if (w.length === 0 || w.length > 6) return null;
    const out = [];
    let i = 0;
    while (i < w.length) {
        let hit = null;
        for (let n = Math.min(3, w.length - i); n >= 1 && !hit; n--) {
            const p = w.slice(i, i + n).join(" ");
            const name = commandNames.find(e => e[0] === p);
            const value = commandValues.find(e => e[0] === p);
            if (name) hit = { name: name[1], n: n };
            else if (value) hit = { value: value[1], n: n };
        }
        if (!hit && /^\d+(\.\d+)?$/.test(w[i])) hit = { value: { number: parseFloat(w[i]) }, n: 1 };
        // "%" only right after its number: "40%", "40 %".
        if (!hit && w[i] === "%" && i > 0 && /^\d+(\.\d+)?$/.test(w[i - 1])) {
            i++;
            continue;
        }
        if (!hit && commandIdle.indexOf(w[i]) >= 0) hit = { idle: true, n: 1 };
        if (!hit) return null;
        if (!hit.idle) out.push(hit);
        i += hit.n;
    }
    return out;
}
// The command the words are, or null. `facts` is what this machine has:
// { has (the control ids it can move), modes ([{ id, label }], the power
// modes offered) }. A command is { id (the control's entry), control, op,
// title }; op is one of { level: 0..1 }, { by: 1 | -1 } (10 points),
// { mute: bool } (the volume), { on: bool }, { mode: id }.
function command(text, facts) {
    const parts = commandWords(text);
    if (!parts) return null;
    const names = parts.filter(p => p.name), values = parts.filter(p => p.value);
    if (names.length > 1 || values.length !== 1 || names.length + values.length !== parts.length) return null;
    const v = values[0].value;
    let id = names.length ? names[0].name : null;
    if (!id) {
        if (v.mute !== undefined) id = "panel:sound";
        else if (v.alone) id = "shell:powermode";
        else return null;
    }
    const f = facts || {};
    if ((f.has || []).indexOf(id) < 0) return null;
    const c = controlOf(id);
    const say = (op, title) => ({ id: id, control: c, op: op, title: title });
    if (c.kind === "slider") {
        const floor = c.min || 0;
        if (v.number !== undefined) {
            if (v.number > 100) return null;
            const n = Math.round(v.number);
            return n < floor
                ? say({ level: floor / 100 }, c.label + " to " + floor + "%, the lowest")
                : say({ level: n / 100 }, c.label + " to " + n + "%");
        }
        if (v.by !== undefined) return say({ by: v.by }, c.label + (v.by > 0 ? " up" : " down") + " 10%");
        if (v.to === "max") return say({ level: 1 }, c.label + " to 100%");
        if (v.to === "min") return say({ level: floor / 100 }, c.label + " to " + floor + "%");
        if (c.what === "volume" && v.mute !== undefined) return say({ mute: v.mute }, v.mute ? "Mute the volume" : "Unmute the volume");
        if (c.what === "volume" && v.on !== undefined) return say({ mute: !v.on }, v.on ? "Unmute the volume" : "Mute the volume");
        return null;
    }
    if (c.kind === "toggle") {
        // The microphone's switch is its mute: "mic off" mutes it.
        if (c.what === "mic") {
            const mute = v.mute !== undefined ? v.mute : v.on !== undefined ? !v.on : null;
            if (mute === null) return null;
            return say({ on: mute }, mute ? "Mute the microphone" : "Unmute the microphone");
        }
        if (v.on === undefined) return null;
        return say({ on: v.on }, c.label + (v.on ? " on" : " off"));
    }
    if (c.kind === "choice" && v.mode !== undefined) {
        const m = (f.modes || []).find(x => x.id === v.mode);
        return m ? say({ mode: m.id }, c.label + ": " + m.label) : null;
    }
    return null;
}
// The level a slider's command moves to from `value` (0..1): the level
// said, or 10 points up or down, held between its floor and full; null
// when there is nothing to move from.
function commandLevel(cmd, value) {
    if (!cmd || cmd.control.kind !== "slider") return null;
    if (cmd.op.level !== undefined) return cmd.op.level;
    if (cmd.op.by === undefined || value === null || value === undefined) return null;
    return Math.max(cmd.control.min || 0, Math.min(100, Math.round(value * 100) + cmd.op.by * 10)) / 100;
}
// What a command's switch writes, given the switch as it is (`state`:
// true, false, or null while the system has not said): the value said,
// never a flip of what is there, and nothing when it is already so
// (Greptile on #368: "dnd off" before the first read flipped null to on).
function commandWrite(op, state) {
    if (!op || op.on === undefined) return null;
    return state === op.on ? null : op.on;
}
// What the setting is now, in a few words, for the command's row: "now
// 65%", "now on", "now Balanced"; "" when the system does not say.
// `now` is { level, muted, on, mode (its label) }.
function commandNow(cmd, now) {
    if (!cmd || !now) return "";
    const c = cmd.control;
    if (c.kind === "slider") {
        if (cmd.op.mute !== undefined) return now.muted ? "now muted" : "now heard";
        return now.level === null || now.level === undefined ? "" : "now " + Math.round(now.level * 100) + "%";
    }
    if (c.kind === "toggle") {
        if (c.what === "mic") return now.on ? "now muted" : "now on";
        return now.on ? "now on" : "now off";
    }
    return now.mode ? "now " + now.mode : "";
}
// The variants among the user's layouts as `simurvan menu keys` takes
// them, LAYOUT:VARIANT joined by commas ("" when none): the text Menu.qml
// compares before writing the keys again.
function variantsOf(layouts) {
    return (layouts || []).filter(l => l && !!l.variant).map(l => l.layout + ":" + l.variant).join(",");
}
// When the keys are written again (Menu.qml): a run asked for while one
// runs is remembered and run once after it, so the file always ends from
// the latest apps and variants. `state` is { running, again }; `ev` is
// "due" (the wait after a change ended) or "exited". Returns the new
// state and whether to start a run now.
function rekeyStep(state, ev) {
    if (ev === "due") {
        if (state.running) return { state: { running: true, again: true }, start: false };
        return { state: { running: true, again: false }, start: true };
    }
    if (state.again) return { state: { running: true, again: false }, start: true };
    return { state: { running: false, again: false }, start: false };
}
// The other way: Latin letters typed while a layout of the user's own was
// meant (ldk on the Persian keys spells mik).
function offKeys(q, layouts, mine) {
    const out = [];
    if (!layouts || !mine || !/^[\u0000-\u007F]*$/.test(q)) return out;
    for (let k = 0; k < mine.length; k++) {
        const m = layouts[mine[k]];
        if (!m) continue;
        // The first level only: a Latin letter typed is the unshifted key.
        const back = {};
        for (const c in m) if (back[m[c]] === undefined && m[c] === m[c].toLowerCase() && !/["<>?:{}|~!@#$%^&*()_+]/.test(m[c])) back[m[c]] = c;
        let r = "";
        let whole = true;
        for (const c of q) {
            if (c === " ") { r += c; continue; }
            if (back[c] === undefined) { whole = false; break; }
            r += back[c];
        }
        if (whole && r !== q) out.push([fold(r), mine[k]]);
    }
    return out;
}
// The same folding with a map back: `s` is the folded title and `at[k]`
// the place in the title of the letter that folded letter k came from.
// Folded in pieces, each piece as long as folding it whole differs from
// folding its code points one by one (か and a combining voicing mark are
// が together), so the folded text is the same as fold() gives and every
// folded letter points back at where its piece starts.
function foldMap(t) {
    let out = "";
    const at = [];
    const src = String(t === null || t === undefined ? "" : t);
    for (let i = 0; i < src.length;) {
        let piece = String.fromCodePoint(src.codePointAt(i));
        let alone = fold(piece);
        let j = i + piece.length;
        while (j < src.length) {
            const next = String.fromCodePoint(src.codePointAt(j));
            const both = fold(piece + next);
            if (both === alone + fold(next)) break;
            piece += next;
            alone = both;
            j += next.length;
        }
        for (let k = 0; k < alone.length; k++) {
            out += alone[k];
            at.push(i);
        }
        i = j;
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
// One entry of the index: the item, its folded title and words, and from
// the keys file (ADR 0303) every name it has in every language (n), those
// names in Latin letters (l) and their sound (s), each a list joined by
// line breaks. `keys` is that file's `apps`, by desktop entry id; an entry
// it does not hold (the shell's own, or before the file is written) still
// gets the sound of its title.
function indexed(items, keys) {
    const out = new Array(items ? items.length : 0);
    for (let k = 0; k < out.length; k++) {
        const it = items[k];
        const t = fold(it.title);
        const own = keys && it.id && it.id.indexOf("app:") === 0 ? keys[it.id.slice(4)] : null;
        const sounds = own && own.s ? own.s.slice() : [];
        if (/^[\u0000-\u007F]*$/.test(t)) sounds.push(skeleton(t));
        out[k] = { it: it, t: t, w: fold(it.words), n: own && own.n ? own.n.join("\n") : "", l: own && own.l ? own.l.join("\n") : "", s: sounds.join("\n") };
    }
    return out;
}
// How well `q` (folded) matches `s` (folded): 0 for no match. The whole of
// it counts most, then its start, then a word's start; letters in order
// with gaps still match (ff finds Firefox).
function score(q, s) {
    if (q === "") return 1;
    if (!s) return 0;
    if (s === q) return 120;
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
// The same over a list of names joined by line breaks, letters together
// only: a whole name, a name's start, a word's start, inside a word.
function scoreIn(q, s) {
    if (q === "" || !s) return 0;
    let at = s.indexOf(q);
    if (at < 0) return 0;
    let best = 0;
    while (at >= 0 && best < 120) {
        const before = at === 0 ? "\n" : s[at - 1];
        const end = at + q.length;
        const after = end >= s.length ? "\n" : s[end];
        const v = before === "\n" ? (after === "\n" ? 120 : 98) : /[\s\-_.]/.test(before) ? 80 : 55;
        if (v > best) best = v;
        at = s.indexOf(q, at + 1);
    }
    return best;
}
// How much use lifts an entry: how often, weighted by how lately.
function frecency(u, nowSeconds) {
    if (!u) return 0;
    const ageDays = Math.max(0, (nowSeconds - u[1]) / 86400);
    return u[0] * (ageDays < 1 ? 4 : ageDays < 7 ? 2 : ageDays < 30 ? 1 : 0.5);
}
// How far each way of matching counts (ADR 0303) within its tier. The
// tiers come first, whatever the score or the use: a hit as typed (the
// title, the names in other languages, the words), then one in Latin
// letters or on another layout's keys, then one by sound.
const weight = { name: 0.96, words: 0.6, latin: 0.8, keys: 0.76, sound: 0.68 };
// The search itself over an index: the best `limit` items for `query`.
// Letters scattered far apart do not crowd out real matches (ADR 0217):
// once something matches well, a hit scoring under 45% of the best of its
// own tier is left out. `lang` (ADR 0303, may be left out) is the keys file's
// { layouts, latin } with the user's own layouts as `mine`; when it has a
// `why` object, each item found another way than as typed gets its way
// there by id: "latin", "sound" or "keys:<layout>".
function rank(index, query, used, nowSeconds, limit, lang) {
    const q = fold(query).trim();
    if (q === "" || !index) return [];
    const ascii = /^[\u0000-\u007F]*$/.test(q);
    const qa = ascii ? q : latinOf(q, lang ? lang.latin : null);
    const qLatin = qa !== q && /^[\u0000-\u007F]*$/.test(qa) ? qa : "";
    const qs = skeleton(ascii ? q : qLatin);
    const sound = qs.replace(/ /g, "").length >= 2 ? qs : "";
    const on = onKeys(String(query).toLowerCase().trim(), lang ? lang.layouts : null, lang ? lang.mine : null);
    const off = offKeys(q, lang ? lang.layouts : null, lang ? lang.mine : null);
    const why = lang && lang.why ? lang.why : null;
    const scored = [];
    // The best score in each tier: a weak hit is left out only beside a
    // far better one of its own tier, never because of another tier.
    const best = [0, 0, 0];
    // Each way of matching is tried only when it could still beat what the
    // entry already has (its weight times the best a match can score).
    const most = 120;
    for (let k = 0; k < index.length; k++) {
        const e = index[k];
        let s = score(q, e.t);
        let how = "";
        let v = 0;
        if (e.n !== "" && s < most * weight.name) { v = scoreIn(q, e.n) * weight.name; if (v > s) { s = v; how = ""; } }
        if (e.w !== "" && s < most * weight.words) { v = score(q, e.w) * weight.words; if (v > s) { s = v; how = ""; } }
        // A later tier is only looked at when no earlier one matched.
        let tier = 0;
        if (s <= 0) {
            tier = 1;
            if (ascii && e.l !== "") { v = scoreIn(q, e.l) * weight.latin; if (v > s) { s = v; how = "latin"; } }
            if (qLatin !== "") {
                v = score(qLatin, e.t);
                v = v > 50 ? v * weight.latin : 0;
                if (v > s) { s = v; how = "latin"; }
                if (e.l !== "") { v = scoreIn(qLatin, e.l) * weight.latin; if (v > s) { s = v; how = "latin"; } }
            }
            if (s < most * weight.keys) {
                for (let j = 0; j < on.length; j++) {
                    v = score(on[j][0], e.t);
                    v = v > 50 ? v * weight.keys : 0;
                    if (v > s) { s = v; how = "keys:" + on[j][1]; }
                    // The names in every language too: Firefox shown as
                    // Firefox spelt in Persian letters keeps "firefox" among them.
                    if (e.n !== "") { v = scoreIn(on[j][0], e.n) * weight.keys; if (v > s) { s = v; how = "keys:" + on[j][1]; } }
                    if (e.w !== "") { v = scoreIn(on[j][0], e.w) * weight.keys * weight.words; if (v > s) { s = v; how = "keys:" + on[j][1]; } }
                }
                for (let j = 0; j < off.length; j++) {
                    if (e.n !== "") { v = scoreIn(off[j][0], e.n) * weight.keys; if (v > s) { s = v; how = "keys:" + off[j][1]; } }
                    v = score(off[j][0], e.t);
                    v = v > 50 ? v * weight.keys : 0;
                    if (v > s) { s = v; how = "keys:" + off[j][1]; }
                }
            }
        }
        if (s <= 0 && sound !== "" && e.s !== "") { tier = 2; s = scoreIn(sound, e.s) * weight.sound; if (s > 0) how = "sound"; }
        if (s <= 0) continue;
        if (s > best[tier]) best[tier] = s;
        if (why && how !== "") why[e.it.id] = how;
        scored.push([s + Math.min(20, frecency(used ? used[e.it.id] : null, nowSeconds) * 2), e.it, s, tier]);
    }
    const kept = scored.filter(x => !(x[2] < best[x[3]] * 0.45));
    kept.sort((a, b) => a[3] - b[3] || b[0] - a[0] || a[1].title.localeCompare(b[1].title));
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
    // ADR 0340: Settings is System, its grid a page of the card.
    { id: "settings", title: "System", icon: "settings", groups: ["setup", "style", "projects", "update"] },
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
// How many rows of a result list are entries: not section names, not a
// sum, not a command (ADR 0311).
function found(rows) {
    let n = 0;
    if (rows) for (const r of rows) if (r.kind !== "Header" && r.kind !== "Calc" && r.kind !== "Command") n++;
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
    // Esc closes the whole menu, from any place in it (ADR 0342).
    if (s.name === "escape") return { owner: "close" };
    if (s.slider) return { owner: "slider" };
    if (rail && s.page && (s.name === "tab" || s.name === "backtab" || s.name === "right"))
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
    { key: ["←→"], title: "A setting found: move it" },
    { key: ["Enter"], title: "A switch found: on or off" },
    { key: ["SHIFT", "Enter"], title: "A setting found: its panel" },
    { key: ["Enter"], title: "A setting typed, as brightness 40: do it" },
    { key: ["ALT", "1–6"], title: "An app used most" },
    { key: ["CTRL", "1–4"], title: "A tab of the strip" },
    { key: ["Backspace"], title: "Erase; with no words, back one level" },
    { key: ["Esc"], title: "Close the menu, from any page" },
    { key: ["Tab"], title: "Pickers: the next picker" },
    { key: ["SHIFT", "Tab"], title: "Pickers: the picker before" },
    { key: ["Enter"], title: "Symbols: type the one chosen" },
    { key: ["SHIFT", "Enter"], title: "Symbols: copy the one chosen" },
    { key: ["←→"], title: "Install: section before, after" },
    { key: ["Space"], title: "Install: add or remove the one chosen" },
    { key: ["Enter"], title: "Install: in its sheet, go ahead" },
    { key: ["Enter"], title: "Default apps: a kind's apps, then use one" },
    { key: ["J"], title: "Keyboard, Default apps: the next row, as ↓" },
    { key: ["K"], title: "Keyboard, Default apps: the row before, as ↑" },
    { key: ["Delete"], title: "Keyboard: remove, press twice" },
    { key: ["ALT", "↑↓"], title: "Keyboard: move a layout" },
    { key: ["Enter"], title: "Clipboard: paste into the window in front" },
    { key: ["SHIFT", "Enter"], title: "Clipboard: copy only" },
    { key: ["ALT", "Enter"], title: "Clipboard: open a link, a picture, a file" },
    { key: ["CTRL", "P"], title: "Clipboard: pin or unpin" },
    { key: ["CTRL", "H"], title: "Clipboard: show a key" },
    { key: ["Delete"], title: "Clipboard: forget the one chosen" },
    { key: ["SHIFT", "Delete"], title: "Clipboard: forget all but the pins, press twice" },
    { key: ["ALT", "1–9"], title: "Clipboard: paste a pin" },
    { key: ["Enter"], title: "Emoji: type it into the window in front" },
    { key: ["SHIFT", "Enter"], title: "Emoji: copy it" },
    { key: ["CTRL", "←→"], title: "Emoji: group before, after" },
    { key: ["CTRL", "1–6"], title: "Emoji: skin tone" }
];

// The pickers (ADR 0342): the pages SUPER+V and SUPER+. open alone, with
// Tab and Shift+Tab between them. `page` is the one open; the next one
// the given way, round at the ends; "" for a page that is not a picker.
var pickers = ["clipboard", "emoji", "symbols"];
function nextPicker(page, step) {
    const at = pickers.indexOf(page);
    if (at < 0) return "";
    const n = pickers.length;
    return pickers[(at + step + n) % n];
}
// Ctrl+1 to Ctrl+9: the tab of that number, -1 for none (ADR 0342).
function tabOfDigit(digit, tabs) {
    return digit >= 1 && digit <= tabs ? digit - 1 : -1;
}
