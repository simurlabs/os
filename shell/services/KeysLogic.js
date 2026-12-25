.pragma library

// The Keys panel (ADR 0229): what it shows and where its keys go. Pure
// functions over plain values: services/Actions.qml hands them the
// actions of actions.json, panels/pages/KeysPage.qml a key it received,
// and tests/shell_keys_test.sh runs them with node.

// The order a chord is said in: SUPER first, then Ctrl, Alt, Shift, then
// the key itself.
var MODS = ["SUPER", "CTRL", "ALT", "SHIFT"];
// How a key is written on its cap.
var CAP = {
    SUPER: "Super", CTRL: "Ctrl", ALT: "Alt", SHIFT: "Shift",
    Return: "Enter", Escape: "Esc", Space: "Space", Tab: "Tab", slash: "/", comma: ","
};
// More words a search finds a key by ("enter" finds SUPER Return).
var SAY = {
    Return: "enter return", Esc: "esc escape", "/": "slash", "←↑↓→": "arrows left right up down", "1–9": "digits numbers",
    "←→": "arrows left right", "↑↓": "arrows up down", "1–6": "digits numbers"
};

function isMod(k) { return MODS.indexOf(String(k).toUpperCase()) >= 0; }
function modName(k) { return String(k).toUpperCase(); }

// A chord in the order it is said, its modifiers named once:
// ["W", "ctrl", "SUPER"] -> ["SUPER", "CTRL", "W"].
function ordered(keys) {
    var mods = [], rest = [];
    for (var i = 0; i < (keys || []).length; i++) {
        var k = keys[i];
        if (isMod(k)) { if (mods.indexOf(modName(k)) < 0) mods.push(modName(k)); }
        else rest.push(String(k));
    }
    mods.sort(function (a, b) { return MODS.indexOf(a) - MODS.indexOf(b); });
    return mods.concat(rest);
}

// The caps a chord is drawn as: [{ label, super }]; SUPER is a symbol
// (super: true), every other key its short name.
function caps(keys) {
    return ordered(keys).map(function (k) {
        return { label: CAP[k] !== undefined ? CAP[k] : k, super: k === "SUPER" };
    });
}

// A chord as words: "Super Ctrl W" (a screen reader, the answer line).
function said(keys) {
    return caps(keys).map(function (c) { return c.label; }).join(" ");
}

// The keys the panel opens on, in the order of actions.json's top_keys;
// an id that is not an action with a key is left out.
function top(actions, ids) {
    var out = [];
    for (var i = 0; i < (ids || []).length; i++) {
        var a = byId(actions, ids[i]);
        if (a && a.key) out.push(a);
    }
    return out;
}

function byId(actions, id) {
    for (var i = 0; i < (actions || []).length; i++) if (actions[i].id === id) return actions[i];
    return null;
}

// The groups as chips: [{ id, title, digit }], 1, 2... in order, then
// All on 0.
function chips(keyGroups) {
    var out = (keyGroups || []).map(function (g, i) { return { id: g.id, title: g.title, digit: String(i + 1) }; });
    out.push({ id: "", title: "All", digit: "0" });
    return out;
}

// The group a digit key picks: "" (All) for 0, a group's id for 1 to its
// count, null for any other digit.
function groupOfDigit(keyGroups, d) {
    d = Number(d);
    if (d === 0) return "";
    if (d >= 1 && d <= (keyGroups || []).length) return keyGroups[d - 1].id;
    return null;
}

// The words a key is said by: "super ctrl w", with the names SAY adds
// ("enter" finds SUPER Return).
function keyWords(a) {
    var k = a.key || [];
    var w = (k.join(" ") + " " + said(k) + " " + k.map(function (x) { return SAY[x] || ""; }).join(" ")).toLowerCase();
    return w.split(/\s+/).filter(function (x) { return x !== ""; });
}

// Does `query` find action `a`? Every word of it in the title (any case,
// anywhere), or every word one of its keys: a word of one or two letters
// is the key itself ("w" is W, never the w in Power), a longer one its
// start ("shi" is Shift).
function matches(a, query) {
    var words = String(query || "").trim().toLowerCase().split(/\s+/).filter(function (w) { return w !== ""; });
    if (!words.length) return true;
    // "wifi" finds Wi-Fi: the title also without its dashes and dots.
    var title = String(a.title).toLowerCase(), bare = title.replace(/[^a-z0-9 ]/g, ""), keys = keyWords(a);
    var inTitle = words.every(function (w) { return title.indexOf(w) >= 0 || bare.indexOf(w) >= 0; });
    var inKeys = words.every(function (w) {
        return keys.some(function (k) { return w.length <= 2 ? k === w : k.indexOf(w) === 0; });
    });
    return inTitle || inKeys;
}

// The rows the panel shows, as two columns: { left, right, flat }. Each
// column is a list of { title } headings and { action } rows; flat is the
// rows in reading order (down the left column, then the right), the
// order Up and Down move in. group "" is All: Open and Window on the
// left, the rest on the right; one group is split in two halves. A
// search looks in every group.
function layout(actions, keyGroups, group, query) {
    var searching = String(query || "").trim() !== "";
    var groups = (keyGroups || []).filter(function (g) { return searching || group === "" || g.id === group; });
    var sections = groups.map(function (g) {
        return {
            title: g.title,
            rows: (actions || []).filter(function (a) { return a.keys === g.id && a.key && matches(a, query); })
        };
    }).filter(function (s) { return s.rows.length > 0; });
    var left = [], right = [];
    function put(col, s, rows, head) {
        if (head) col.push({ title: s.title });
        for (var i = 0; i < rows.length; i++) col.push({ action: rows[i] });
    }
    if (sections.length === 1 && sections[0].rows.length > SPLIT) {
        var s = sections[0], half = Math.ceil(s.rows.length / 2);
        put(left, s, s.rows.slice(0, half), true);
        if (s.rows.length > half) put(right, s, s.rows.slice(half), false);
    } else {
        // Whole sections, the left column filled until it holds half.
        var total = 0, i;
        for (i = 0; i < sections.length; i++) total += sections[i].rows.length + 1;
        var n = 0;
        for (i = 0; i < sections.length; i++) {
            var sec = sections[i];
            var toLeft = i === 0 || (n + (sec.rows.length + 1) / 2 <= total / 2 && right.length === 0);
            put(toLeft ? left : right, sec, sec.rows, true);
            if (toLeft) n += sec.rows.length + 1;
        }
    }
    place(left);
    place(right);
    var flat = [];
    left.concat(right).forEach(function (it) { if (it.action) flat.push(it.action); });
    return { left: left, right: right, flat: flat };
}

// ADR 0315: each entry's height and its top in its column (a row 34 px, a
// title 28, 2 between them, as the page draws them), so the page knows
// where an entry is before it is built, and builds only those near the
// view.
var ROW_H = 34, TITLE_H = 28, GAP = 2, NEAR = 120;
function place(col) {
    var top = 0;
    for (var i = 0; i < col.length; i++) {
        col[i].h = col[i].action ? ROW_H : TITLE_H;
        col[i].top = top;
        top += col[i].h + GAP;
    }
}

// Whether an entry is within NEAR px of the part of the list in view
// (contentY to contentY + height).
function near(entry, contentY, height) {
    return entry.top + entry.h >= contentY - NEAR && entry.top <= contentY + height + NEAR;
}

// The Keys panel's whole sheet: { actions, keyGroups }, actions.json's
// actions and groups, then the keys inside the menu (MenuText.keys) as one
// more group, Menu (ADR 0255; "Inside the menu" in the guide), found by
// a word like any other. They are the menu's own keys, not the desktop's: no bind, so
// Enter runs none of them and a chord pressed is never one of them.
var MENU_GROUP = { id: "menu", title: "Menu" };
function sheet(doc, menuKeys) {
    var acts = (doc && doc.actions) || [], groups = (doc && doc.key_groups) || [];
    var inside = (menuKeys || []).map(function (k, i) {
        return { id: "menu-key:" + i, title: k.title, key: k.key, keys: MENU_GROUP.id };
    });
    return { actions: acts.concat(inside), keyGroups: inside.length ? groups.concat([MENU_GROUP]) : groups };
}

// A group longer than this is split in two columns.
var SPLIT = 6;

// The most entries (headings and rows) one column holds for any one
// group: the list's height, the same for every chip.
function tallest(actions, keyGroups) {
    var most = 0;
    for (var i = 0; i < (keyGroups || []).length; i++) {
        var l = layout(actions, keyGroups, keyGroups[i].id, "");
        most = Math.max(most, l.left.length, l.right.length);
    }
    return most;
}

// ---- A key the panel received, as a chord

// Qt's key codes the panel names (Qt::Key).
var NAMED = {
    0x01000000: "Esc", 0x01000001: "Tab", 0x01000002: "Tab", 0x01000004: "Return", 0x01000005: "Return",
    0x01000012: "Left", 0x01000013: "Up", 0x01000014: "Right", 0x01000015: "Down",
    0x20: "Space", 0x2f: "/", 0x2c: ",", 0x01000003: "Backspace", 0x01000007: "Delete"
};
var MODKEYS = [0x01000020, 0x01000021, 0x01000022, 0x01000023, 0x01000053, 0x01000054, 0x01001103];

// Only a modifier pressed (Shift, Ctrl, Alt, Super down on its own).
function onlyModifier(code) { return MODKEYS.indexOf(code) >= 0; }

// The key's own name: a letter or digit by its code (Ctrl+W carries no
// text), a named key, else the character it typed; "" for none.
function keyName(code, text) {
    if (code >= 0x41 && code <= 0x5a) return String.fromCharCode(code);
    if (code >= 0x30 && code <= 0x39) return String.fromCharCode(code);
    if (NAMED[code] !== undefined) return NAMED[code];
    if (text && text.length === 1 && text >= " " && text !== "\u007f") return text.toUpperCase();
    return "";
}

// The chord a key press is, SUPER first. mods: { super, ctrl, alt, shift }.
// Every Simurvan key starts with SUPER and Hyprland takes those chords
// before any window sees them, so SUPER is assumed (assumeSuper) when the
// panel sees a chord without it: Ctrl+W asks about SUPER Ctrl W. Shift is
// left out of a symbol's chord: it is how / is typed on many keyboards.
function chordOf(code, text, mods, assumeSuper) {
    var k = keyName(code, text);
    if (k === "" || onlyModifier(code)) return [];
    var out = [];
    if (mods.super || assumeSuper) out.push("SUPER");
    if (mods.ctrl) out.push("CTRL");
    if (mods.alt) out.push("ALT");
    if (mods.shift && /^[A-Z0-9]$|^(Return|Esc|Tab|Space|Left|Right|Up|Down)$/.test(k)) out.push("SHIFT");
    out.push(k);
    return out;
}

// Is this key press a chord to look up (rather than typing or the panel's
// own keys)? Yes with Ctrl, Alt or Super held, or any key while the panel
// waits for one (Tab: "Press a key").
function isChord(mods, waiting) {
    return !!(waiting || mods.super || mods.ctrl || mods.alt);
}

// The written key of actions.json as a comparable chord.
function norm(keys) {
    return ordered(keys).map(function (k) {
        if (k === "Esc" || k === "Escape") return "Esc";
        return isMod(k) ? k : (k.length === 1 ? k.toUpperCase() : k);
    });
}

// The action a chord is, or null. A family matches its pattern: ←↑↓→ any
// arrow (and H J K L, which keys.lua binds with them), 1–9 any digit 1 to 9.
function find(actions, chord) {
    var c = norm(chord);
    if (!c.length) return null;
    var cm = c.slice(0, -1).join("+"), ck = c[c.length - 1];
    for (var i = 0; i < (actions || []).length; i++) {
        var a = actions[i];
        if (!a.key) continue;
        var n = norm(a.key);
        if (n.slice(0, -1).join("+") !== cm) continue;
        var k = n[n.length - 1];
        if (k === ck) return a;
        if (k === "←↑↓→" && /^(Left|Right|Up|Down|H|J|K|L)$/.test(ck)) return a;
        if (k === "1–9" && /^[1-9]$/.test(ck)) return a;
    }
    return null;
}

// What the answer line says for a chord that is no action: SUPER Alt is
// the person's own (keys.lua never binds it), anything else is free.
function freeWord(chord) {
    var c = norm(chord);
    if (c.indexOf("SUPER") >= 0 && c.indexOf("ALT") >= 0) return "Yours: Simurvan never binds Super Alt";
    return "Not used";
}

// ---- Enter: what running an action asks for

// { kind: "ipc", args } runs the shell's IPC call its key runs (keys.lua:
// qs ipc call shell <call>); { kind: "hypr", expr } asks Hyprland for the
// very dispatcher keys.lua bound the key to (simurvan.action, keys.lua);
// { kind: "close" } for the Keys panel itself; null for what is not one
// key (a family: SUPER and an arrow) or does nothing.
function plan(a) {
    if (!a || !a["do"] || !a.bind) return null;
    if (a.id === "panel:keys") return { kind: "close" };
    var d = String(a["do"]), at = d.indexOf(":");
    var kind = d.slice(0, at), arg = d.slice(at + 1);
    if (kind === "shell") return { kind: "ipc", args: arg.split(" ") };
    return { kind: "hypr", expr: "simurvan.action(" + luaString(a.id) + ")" };
}

// After the panel has left the screen: a picture of the screen waits for
// it (as the menu's tools do), anything else goes at once.
function delay(a) {
    return a && String(a["do"] || "").indexOf("exec:grim") === 0 ? 220 : 0;
}

function luaString(s) {
    return "\"" + String(s).replace(/\\/g, "\\\\").replace(/"/g, "\\\"").replace(/[\r\n]/g, " ") + "\"";
}

// The keys at the panel's foot; `groups` is how many group chips there
// are (0 is All, 1 to groups each one).
function hints(waiting, searching, groups) {
    if (waiting) return [["Any key", "Look it up"], ["Esc", "Stop"]];
    return [["Type", "Find"], ["Tab", "Press a key"], ["0–" + groups, "Group"], ["↑↓", "Move"], ["Enter", "Run"], ["Esc", searching ? "Clear" : "Close"]];
}
