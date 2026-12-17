.pragma library

// The keyboard's pure part (ADR 0227): the switch's words, the list of
// languages the Typing row opens, each with its layouts, and the words on a
// layout's chip. No QML here, so tests run it with node.

// The switches people use; any other the system has stays choosable when it
// is the one set.
var COMMON_SWITCHES = [
    { id: "grp:alt_shift_toggle", label: "Alt+Shift" },
    { id: "grp:toggle", label: "Right Alt" },
    { id: "grp:ctrl_shift_toggle", label: "Ctrl+Shift" },
    { id: "grp:caps_toggle", label: "Caps Lock" }
];

// The switch choices: the common four, and the one set when it is another.
function switches(current, known) {
    if (!current || COMMON_SWITCHES.some(function (c) { return c.id === current; }))
        return COMMON_SWITCHES;
    var hit = (known || []).find(function (c) { return c.option === current; });
    return COMMON_SWITCHES.concat([{ id: current, label: hit ? hit.title : current }]);
}

// "Alt+Shift": the key that switches, in words; "" when none is set.
function switchLabel(current, known) {
    if (!current)
        return "";
    var s = switches(current, known).find(function (c) { return c.id === current; });
    return s ? s.label : current;
}

// The line under the large name on the bar's panel: the key that switches,
// once there is something to switch to.
function switchLine(count, label) {
    return count > 1 && label !== "" ? label + " switches" : "";
}

function same(a, b) {
    return a.layout === b.layout && (a.variant || "") === (b.variant || "");
}

// Is this layout one of the person's?
function added(layouts, l) {
    return (layouts || []).some(function (c) { return same(c, l); });
}

// The words on a layout's chip inside its language: the variant's own part
// of the title ("with Persian keypad" for "Persian (with Persian keypad)",
// "AZERTY" for "German: AZERTY"), "Standard" for the language's own layout,
// the whole title when it names another language ("Azerbaijani (Iran)").
function chipLabel(title, language) {
    if (title === language)
        return "Standard";
    if (title.indexOf(language + " (") === 0 && title.charAt(title.length - 1) === ")")
        return title.slice(language.length + 2, -1);
    if (title.indexOf(language + ": ") === 0)
        return title.slice(language.length + 2);
    // "English (UK, Dvorak)" inside "English (UK)", and "English
    // (Colemak)" inside "English (US)".
    if (language.charAt(language.length - 1) === ")" && title.charAt(title.length - 1) === ")") {
        var open = language.slice(0, -1) + ", ";
        if (title.indexOf(open) === 0)
            return title.slice(open.length, -1);
        var base = language.slice(0, language.indexOf(" (") + 2);
        if (base.length > 2 && title.indexOf(base) === 0)
            return title.slice(base.length, -1);
    }
    return title;
}

// Words people type for a language that its English name does not hold.
var ALIASES = { farsi: "ir", parsi: "ir", fa: "ir" };

// The languages the Typing row lists: [{ layout, title, mine, layouts:
// [{ layout, variant, title, label, added }] }]. One language per layout
// code, named by the code's own layout; its layouts are its own first, then
// its variants A to Z. `query` (a language, a code, a variant's name) keeps
// the languages it names, and inside a language found only by a variant,
// the layouts it names; the two letters the bar shows ("fa") name a
// language too; among equal matches the person's own come first. With
// nothing typed: the person's languages first, then A to Z.
function languages(catalogue, query, layouts, shorts) {
    var all = (catalogue && catalogue.layouts) || [];
    var byCode = {};
    var order = [];
    for (var i = 0; i < all.length; i++) {
        var l = all[i];
        // xkb's placeholder for a file of one's own, not a language.
        if (l.layout === "custom")
            continue;
        if (!byCode[l.layout]) {
            byCode[l.layout] = { layout: l.layout, title: "", items: [] };
            order.push(l.layout);
        }
        if ((l.variant || "") === "")
            byCode[l.layout].title = l.title;
        byCode[l.layout].items.push(l);
    }
    var q = (query || "").trim().toLowerCase();
    var out = [];
    for (var k = 0; k < order.length; k++) {
        var g = byCode[order[k]];
        var title = g.title || g.layout;
        // Its own layout first, then its own variants by their words, then
        // the layouts of other languages it holds ("Azerbaijani (Iran)").
        var rank = function (x) {
            return (x.variant || "") === "" ? 0 : chipLabel(x.title, title) !== x.title ? 1 : 2;
        };
        var items = g.items.slice().sort(function (a, b) {
            return rank(a) - rank(b) || chipLabel(a.title, title).localeCompare(chipLabel(b.title, title));
        });
        var score = 1;
        if (q !== "") {
            var t = title.toLowerCase();
            if (g.layout === q || ALIASES[q] === g.layout) score = 100;
            else if (shorts && (shorts[g.layout] || "").toLowerCase() === q) score = 90;
            else if (t.indexOf(q) === 0) score = 80;
            else if (t.indexOf(" " + q) >= 0 || t.indexOf("(" + q) >= 0) score = 60;
            else score = 0;
            if (score === 0) {
                items = items.filter(function (x) {
                    return x.title.toLowerCase().indexOf(q) >= 0 || (x.variant || "").toLowerCase().indexOf(q) >= 0;
                });
                if (items.length === 0)
                    continue;
                score = 20;
            }
        }
        var mine = items.some(function (x) { return added(layouts, x); });
        out.push({
            layout: g.layout,
            title: title,
            mine: mine,
            score: score,
            layouts: items.map(function (x) {
                return { layout: x.layout, variant: x.variant || "", title: x.title, label: chipLabel(x.title, title), added: added(layouts, x) };
            })
        });
    }
    out.sort(function (a, b) {
        if (q === "")
            return (b.mine - a.mine) || a.title.localeCompare(b.title);
        return (b.score - a.score) || (b.mine - a.mine) || a.title.localeCompare(b.title);
    });
    return out;
}

// The first layout of a language not yet added, else its first: where the
// chip cursor starts.
function firstFree(language) {
    if (!language)
        return 0;
    var i = language.layouts.findIndex(function (x) { return !x.added; });
    return i < 0 ? 0 : i;
}

// Step a cursor by one, held inside 0..n-1.
function step(at, by, n) {
    return n <= 0 ? 0 : Math.max(0, Math.min(n - 1, at + by));
}
