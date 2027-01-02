.pragma library
// The words and sums of "More themes" (ADR 0420), kept apart from the
// QML so node can test them (tests/shell_catalog_test.sh). Nothing here
// runs anything.

// A page of the grid: as many cards as one look shows, a few times over.
var PAGE = 60;

// The filters Tab goes through, and the sorts a key cycles.
var modes = [{ id: "", label: "All" }, { id: "dark", label: "Dark" }, { id: "light", label: "Light" }];
var sorts = [{ id: "stars", label: "Most stars" }, { id: "newest", label: "Newest" }, { id: "name", label: "Name" }];

function nextOf(list, id, step) {
    const at = Math.max(0, list.findIndex(x => x.id === id));
    const n = list.length;
    return list[(at + step + n) % n].id;
}
function nextMode(id, step) {
    return nextOf(modes, id, step === undefined ? 1 : step);
}
function nextSort(id) {
    return nextOf(sorts, id, 1);
}
function labelOf(list, id) {
    const x = list.find(m => m.id === id);
    return x ? x.label : "";
}

// `simurvan theme catalog --json` for one page. Offline first: what is
// kept on disk shows at once; the same page then asks the network (at
// most once an hour, ADR 0420 section 5) and fetches its previews.
function args(query, mode, sort, offset, offline) {
    const a = ["simurvan", "theme", "catalog", "--json", "--sort", sort || "stars", "--offset", String(offset || 0), "--limit", String(PAGE)];
    if (query && query.trim() !== "")
        a.push("--query", query.trim());
    if (mode === "dark" || mode === "light")
        a.push("--mode", mode);
    a.push(offline ? "--offline" : "--previews");
    return a;
}

// One page as the backend writes it, or null when it is not one.
function page(text) {
    try {
        const j = JSON.parse(text);
        if (!j || !Array.isArray(j.entries))
            return null;
        return j;
    } catch (e) {
        return null;
    }
}

// The cards after a page came: the first page stands alone; a later one
// is added once (a slug never twice).
function merged(have, pg, offset) {
    const base = offset > 0 ? have.slice(0, offset) : [];
    // No prototype: a slug such as "constructor" or "__proto__" is a
    // theme's name like any other (Greptile on #520).
    const seen = Object.create(null);
    for (const e of base)
        seen[e.slug] = true;
    for (const e of pg.entries)
        if (!seen[e.slug]) {
            seen[e.slug] = true;
            base.push(e);
        }
    return base;
}

// The large preview kept for a theme, read by its own name only: "" when
// there is none, so a name such as "constructor" or "__proto__" never
// reads an object's prototype (Greptile on #520).
function previewOf(map, slug) {
    if (!map || typeof slug !== "string" || !Object.prototype.hasOwnProperty.call(map, slug))
        return "";
    const p = map[slug];
    return typeof p === "string" ? p : "";
}

// The previews with one more: a new map with no prototype, the old one
// untouched; only a fetched path (one that starts with "/") is kept, so a
// failed one is asked again.
function withPreview(map, slug, path) {
    const m = Object.create(null);
    if (map)
        for (const k of Object.keys(map))
            m[k] = map[k];
    if (typeof slug === "string" && typeof path === "string" && path.startsWith("/"))
        m[slug] = path;
    return m;
}

// What Enter runs for a card: a theme installed already is worn as it
// is (`theme set <name>`), never fetched again, so it wears offline and
// after one's own edits; any other is installed first, with its progress
// (Greptile on #520).
function wearCommand(slug, installed) {
    if (typeof installed === "string" && installed !== "")
        return ["simurvan", "theme", "set", installed];
    return ["simurvan", "theme", "install", slug, "--progress"];
}

// `progress <done> <total>` from `theme install --progress`, as a share
// of one, or -1 for any other line.
function progressOf(line) {
    const m = /^progress (\d+) (\d+)$/.exec(String(line).trim());
    if (!m)
        return -1;
    const done = Number(m[1]);
    const total = Number(m[2]);
    return total > 0 ? Math.min(1, done / total) : 0;
}

// The name `theme install` gave the theme it installed (the first, the
// mode to start in): "installed <name> by ...".
function installedName(text) {
    const m = /^installed (\S+) by /m.exec(String(text));
    return m ? m[1] : "";
}

// How large, as people read it.
function sizeText(mb) {
    const n = Number(mb);
    if (!(n > 0))
        return "";
    return n < 1 ? "Under 1 MB" : n + " MB";
}

// The readability badge (ADR 0399): every theme is worn readable; the
// words say whether it was lifted to be.
function badgeText(badge) {
    switch (badge) {
    case "readable":
        return "Readable";
    case "auto-fixed":
        return "Auto-fixed";
    case "warn":
        return "Warn";
    default:
        return "";
    }
}

// The strip of colours along a card's foot, drawn from the palette, so a
// card is whole when its picture is missing.
function strip(colors) {
    const c = colors || {};
    return [c.base, c.accent, c.red, c.yellow, c.green, c.cyan, c.blue, c.magenta, c.text].filter(x => typeof x === "string" && /^#[0-9a-fA-F]{6}$/.test(x));
}

// Cards across, for a grid of `width` with cards at least `min` wide.
function columns(width, min) {
    return Math.max(1, Math.floor(width / Math.max(1, min)));
}

// The key moves across the grid: left, right, up, down; -1 never.
function move(index, n, cols, key) {
    if (n <= 0)
        return 0;
    switch (key) {
    case "left":
        return Math.max(0, index - 1);
    case "right":
        return Math.min(n - 1, index + 1);
    case "up":
        return index - cols >= 0 ? index - cols : index;
    case "down":
        return Math.min(n - 1, index + cols);
    case "pageup":
        return Math.max(0, index - cols * 3);
    case "pagedown":
        return Math.min(n - 1, index + cols * 3);
    default:
        return index;
    }
}

// Whether the grid should ask for the next page: the choice is within
// two rows of the end and more are listed.
function wantsMore(index, have, total, cols) {
    return have < total && index >= have - cols * 2;
}

// What the foot says while a theme installs, and after.
function stateText(state, share, name) {
    switch (state) {
    case "installing":
        return share >= 0 ? "Installing " + Math.round(share * 100) + "%" : "Installing";
    case "wearing":
        return "Wearing " + name;
    case "done":
        return "Worn: " + name + ", in Themes under Community themes";
    case "failed":
        return "Could not install";
    default:
        return "";
    }
}
