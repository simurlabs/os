.pragma library
.import "../../services/MenuText.js" as MenuText
// System's short lists and its search (ADR 0340): the actions each page of
// System gathers, and every setting found by words, with the page it
// lives in.

var lists = {
    security: { title: "Security", ids: ["sys:password", "shell:fingerprint"] },
    updates: { title: "Updates", ids: ["panel:updates", "menu:channel", "shell:earlier", "panel:firmware", "sys:time-sync"] },
    fix: { title: "Fix a problem", ids: ["sys:wifi-restart", "sys:bluetooth-restart", "sys:sound-restart", "sys:shell-restart", "sys:doctor"] }
};

// The rows of a list: the menu's items by id, one it does not know left out.
function rows(list, items) {
    var spec = lists[list];
    if (!spec) return [];
    var out = [];
    for (var i = 0; i < spec.ids.length; i++) {
        var it = items.find(function (x) { return x.id === spec.ids[i]; });
        if (it) out.push(it);
    }
    return out;
}

// Folded as the menu's search folds (any case, any script's marks), and
// without the marks between letters, so "wifi" finds "Wi-Fi".
function bare(s) {
    return MenuText.fold(s).replace(/[^\p{L}\p{N}]+/gu, "");
}
// Every setting whose name or search words have each of the words: the
// settings first, as { id, title, icon, note, path: its section }, then
// the actions inside the lists, as { id, title, icon, note: "", path: the
// list's title }. A setting's words are its own (`words`) and those the
// menu gives its action, so "volume" finds Sound (review on #400).
function find(words, sections, items) {
    var parts = MenuText.fold(String(words || "")).trim().split(/\s+/).map(bare).filter(function (p) { return p !== ""; });
    if (parts.length === 0) return [];
    var byId = {};
    items.forEach(function (it) { byId[it.id] = it; });
    function has(title, more) {
        var hay = bare(title) + " " + String(more || "").split(/\s+/).map(bare).join(" ");
        return parts.every(function (p) { return hay.indexOf(p) >= 0; });
    }
    var out = [];
    sections.forEach(function (s) {
        s.tiles.forEach(function (t) {
            var it = byId[t.id];
            if (has(t.title, (t.words || "") + " " + (it ? it.words : "")))
                out.push({ id: t.id, title: t.title, icon: t.icon, note: t.note, path: s.title });
        });
    });
    Object.keys(lists).forEach(function (k) {
        rows(k, items).forEach(function (it) {
            if (has(it.title, it.words)) out.push({ id: it.id, title: it.title, icon: it.icon, note: "", path: lists[k].title });
        });
    });
    return out;
}
