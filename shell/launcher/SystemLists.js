.pragma library
// System's short lists and its search (ADR 0340): the actions each page of
// System gathers, and every setting found by words, with the page it
// lives in.

var lists = {
    security: { title: "Security", ids: ["sys:password", "shell:fingerprint"] },
    updates: { title: "Updates", ids: ["panel:updates", "shell:earlier", "panel:firmware", "sys:time-sync"] },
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

// Every setting whose name has the words (any case, each word anywhere in
// the name): the tiles first, as { id, title, icon, note, path: its
// section }, then the actions inside the lists, as { id, title, icon,
// note: "", path: the list's title }.
function find(words, sections, items) {
    var q = String(words || "").trim().toLowerCase();
    if (q === "") return [];
    var parts = q.split(/\s+/);
    function has(name) {
        var n = String(name).toLowerCase();
        return parts.every(function (p) { return n.indexOf(p) >= 0; });
    }
    var out = [];
    sections.forEach(function (s) {
        s.tiles.forEach(function (t) {
            if (has(t.title)) out.push({ id: t.id, title: t.title, icon: t.icon, note: t.note, path: s.title });
        });
    });
    Object.keys(lists).forEach(function (k) {
        rows(k, items).forEach(function (it) {
            if (has(it.title)) out.push({ id: it.id, title: it.title, icon: it.icon, note: "", path: lists[k].title });
        });
    });
    return out;
}
