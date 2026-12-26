.pragma library

// The clipboard's history (ADR 0329), as plain functions over a list of
// entries, newest first, so the shell and tests/shell_clipboard_test.sh
// run the same code. An entry:
//   { id, type: "text" | "image", kind, text, path, mime, width, height,
//     bytes, at (ms), from (the app it came from), pinned, pinnedAt }
// `kind` is what `simurvan clip capture` read the words as: link, email,
// phone, color, file, code, secret or text; an image's kind is "image".

// How many entries are kept, pins aside.
const LIMIT = 200;
// Pins, each pasted with Alt and its number.
const PINS = 9;
// A secret is never written down, and forgets itself after this long.
const SECRET_MS = 60 * 1000;

function key(e) {
    return e.type === "image" ? "image:" + e.path : "text:" + e.text;
}

// The entry a capture line makes, or null for a line that is not one.
function fromCapture(line, now, from, id) {
    if (!line || (line.type !== "text" && line.type !== "image"))
        return null;
    const e = { id: id, type: line.type, at: now, from: from || "", pinned: false, pinnedAt: 0 };
    if (line.mime === "text/uri-list")
        e.mime = "text/uri-list";
    if (line.type === "image") {
        if (!line.path)
            return null;
        e.kind = "image";
        e.path = String(line.path);
        e.mime = String(line.mime || "image/png");
        e.width = Number(line.width) || 0;
        e.height = Number(line.height) || 0;
        e.bytes = Number(line.bytes) || 0;
    } else {
        if (typeof line.text !== "string" || line.text.trim() === "")
            return null;
        e.kind = String(line.kind || "text");
        e.text = line.text;
    }
    return e;
}

// ADR 0334: a one-time code the shell itself just copied (a notification's
// Copy) is a secret here: shown masked, never written down, gone after a
// minute. `pending` is the list of { text, at } that Notifications.copy
// left, one per copy, so a second copy never takes the first one's place;
// the copy that comes back from the clipboard within CODE_MS with the same
// words is one of them.
const CODE_MS = 5000;
function codeFor(e, pending, now) {
    if (!e || e.type !== "text" || !Array.isArray(pending))
        return -1;
    const t = e.text.trim();
    return pending.findIndex(p => p && typeof p.text === "string" && p.text !== "" && p.text === t && now >= p.at && now - p.at <= CODE_MS);
}
function asCode(e, pending, now) {
    return codeFor(e, pending, now) < 0 ? e : Object.assign({}, e, { kind: "secret" });
}
// The copies still on their way after `e` came back: the one it was, and
// any older than CODE_MS, are gone.
function pendingAfter(pending, e, now) {
    const i = codeFor(e, pending, now);
    return (pending || []).filter((p, j) => j !== i && p && now >= p.at && now - p.at <= CODE_MS);
}

// A new copy on top. The same thing copied again moves up, keeping its pin.
// Past the limit the oldest unpinned go. Returns { list, dropped } where
// `dropped` are the entries that left (their pictures may be swept).
function add(list, e, limit) {
    const max = limit === undefined ? LIMIT : limit;
    const k = key(e);
    const old = list.find(x => key(x) === k);
    const top = old ? Object.assign({}, e, { id: old.id, pinned: old.pinned, pinnedAt: old.pinnedAt, from: old.from || e.from }) : e;
    // A secret copied again within its minute (from the history, or the
    // same words) stays a secret: never written down (ADR 0334).
    // Only while the old one is still a secret: a copy by hand after its
    // minute is what it is.
    if (old && old.kind === "secret" && top.type === "text" && top.at - old.at < SECRET_MS)
        top.kind = "secret";
    // Files copied as a list stay files when the same words come again.
    if (old && old.mime && !top.mime)
        top.mime = old.mime;
    return trim([top].concat(list.filter(x => key(x) !== k)), max);
}

// The oldest unpinned past the limit go; returns { list, dropped }.
function trim(list, limit) {
    const max = limit === undefined ? LIMIT : limit;
    const out = [];
    const dropped = [];
    let unpinned = 0;
    for (const x of list) {
        if (x.pinned || unpinned < max) {
            out.push(x);
            if (!x.pinned)
                unpinned++;
        } else
            dropped.push(x);
    }
    return { list: out, dropped: dropped };
}

function remove(list, id) {
    return list.filter(x => x.id !== id);
}

// Everything but the pins.
function clear(list) {
    return list.filter(x => x.pinned);
}

// Pins in the order they were pinned; a tenth pin is refused (null).
function pins(list) {
    return list.filter(x => x.pinned).sort((a, b) => a.pinnedAt - b.pinnedAt);
}
// The caller trims after an unpin: one more unpinned may pass the limit.
function togglePin(list, id, now) {
    const e = list.find(x => x.id === id);
    if (!e || e.kind === "secret")
        return null;
    if (!e.pinned && pins(list).length >= PINS)
        return null;
    return list.map(x => x.id === id ? Object.assign({}, x, { pinned: !x.pinned, pinnedAt: x.pinned ? 0 : now }) : x);
}

// What is written to the history file: never a secret.
function toFile(list, paused) {
    return JSON.stringify({ version: 1, paused: !!paused, entries: list.filter(x => x.kind !== "secret") }, null, 1);
}
// The history file read back: entries that make sense, newest first.
function fromFile(text) {
    let v;
    try {
        v = JSON.parse(text);
    } catch (e) {
        return { list: [], paused: false };
    }
    const raw = v && Array.isArray(v.entries) ? v.entries : [];
    const list = [];
    const seen = {};
    for (const x of raw) {
        if (!x || typeof x !== "object" || (x.type !== "text" && x.type !== "image") || x.kind === "secret")
            continue;
        if (x.type === "text" && (typeof x.text !== "string" || x.text === ""))
            continue;
        if (x.type === "image" && typeof x.path !== "string")
            continue;
        const k = key(x);
        if (seen[k])
            continue;
        seen[k] = true;
        list.push(x);
    }
    list.sort((a, b) => (b.at || 0) - (a.at || 0));
    return { list: trim(list).list, paused: !!(v && v.paused) };
}

// Secrets older than SECRET_MS gone.
function expire(list, now) {
    return list.filter(x => x.kind !== "secret" || now - x.at < SECRET_MS);
}
// "0:42": how long a secret has left.
function forgetIn(e, now) {
    const s = Math.max(0, Math.ceil((SECRET_MS - (now - e.at)) / 1000));
    return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
}

// A link's place and the rest: "github.com", "/simurlabs/os/pull/387".
function linkParts(text) {
    const t = String(text).trim().replace(/^https?:\/\//i, "");
    const cut = t.search(/[\/?#]/);
    const host = cut < 0 ? t : t.slice(0, cut);
    return { host: host.replace(/^www\./i, ""), rest: cut < 0 ? "" : t.slice(cut) };
}

// The file names a file copy holds.
function fileNames(text) {
    return String(text).split(/\r?\n/).map(l => l.trim()).filter(l => l.startsWith("file://")).map(l => {
        let p = l.slice(7).replace(/^localhost/, "");
        try {
            p = decodeURIComponent(p);
        } catch (e) {}
        return p.split("/").filter(s => s !== "").pop() || p;
    });
}

// The one line a row shows.
function label(e) {
    if (e.type === "image")
        return "Image";
    if (e.kind === "secret")
        return "Key";
    if (e.kind === "link") {
        const p = linkParts(e.text);
        return p.host + p.rest;
    }
    if (e.kind === "file") {
        const n = fileNames(e.text);
        return n.length > 0 ? n[0] : "Files";
    }
    return String(e.text).replace(/\s+/g, " ").trim().slice(0, 300);
}
// What follows the line, quieter: a picture's size, more files, the lines.
function detail(e) {
    if (e.type === "image")
        return e.width && e.height ? e.width + " \u00d7 " + e.height : "";
    if (e.kind === "file") {
        const n = fileNames(e.text).length;
        return n > 1 ? "and " + (n - 1) + " more" : "";
    }
    if (e.kind === "secret")
        return "";
    const lines = String(e.text).split(/\r?\n/).length;
    return lines > 1 ? lines + " lines" : "";
}

// A colour three ways, from #rgb, #rrggbb(aa), rgb() or hsl().
function color(text) {
    const t = String(text).trim().toLowerCase();
    let r, g, b;
    let m = t.match(/^#([0-9a-f]{3,8})$/);
    if (m && [3, 4, 6, 8].indexOf(m[1].length) >= 0) {
        let h = m[1];
        if (h.length <= 4)
            h = h.split("").map(c => c + c).join("");
        r = parseInt(h.slice(0, 2), 16);
        g = parseInt(h.slice(2, 4), 16);
        b = parseInt(h.slice(4, 6), 16);
    } else if ((m = t.match(/^rgba?\(\s*([\d.]+%?)[\s,]+([\d.]+%?)[\s,]+([\d.]+%?)/))) {
        // Each channel 0 to 255, or a percentage of it.
        const ch = v => Math.round(Math.min(255, v.endsWith("%") ? parseFloat(v) * 255 / 100 : parseFloat(v)));
        r = ch(m[1]);
        g = ch(m[2]);
        b = ch(m[3]);
    } else if ((m = t.match(/^hsla?\(\s*(-?[\d.]+)(?:deg)?[\s,]+([\d.]+)%[\s,]+([\d.]+)%/))) {
        // A hue past a turn, or below zero, is the same hue.
        const hh = ((+m[1] % 360) + 360) % 360 / 360, s = Math.min(100, +m[2]) / 100, l = Math.min(100, +m[3]) / 100;
        const q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
        const f = x => {
            x = (x + 1) % 1;
            return x < 1 / 6 ? p + (q - p) * 6 * x : x < 1 / 2 ? q : x < 2 / 3 ? p + (q - p) * (2 / 3 - x) * 6 : p;
        };
        r = Math.round(f(hh + 1 / 3) * 255);
        g = Math.round(f(hh) * 255);
        b = Math.round(f(hh - 1 / 3) * 255);
    } else
        return null;
    const hex = "#" + [r, g, b].map(v => v.toString(16).padStart(2, "0")).join("").toUpperCase();
    const R = r / 255, G = g / 255, B = b / 255;
    const max = Math.max(R, G, B), min = Math.min(R, G, B), l = (max + min) / 2;
    let h = 0, s = 0;
    if (max !== min) {
        const d = max - min;
        s = l > 0.5 ? d / (2 - max - min) : d / (max + min);
        h = max === R ? (G - B) / d + (G < B ? 6 : 0) : max === G ? (B - R) / d + 2 : (R - G) / d + 4;
        h *= 60;
    }
    return {
        hex: hex,
        rgb: r + ", " + g + ", " + b,
        hsl: Math.round(h) + "\u00b0, " + Math.round(s * 100) + "%, " + Math.round(l * 100) + "%",
        css: hex
    };
}

// Every word must be found, in the words, the app, or the kind's name
// ("image", "link", "colour", "key" find those kinds).
const KIND_WORDS = {
    image: "image picture screenshot photo",
    link: "link url web address",
    email: "email mail address",
    phone: "phone number tel",
    color: "color colour hex",
    file: "file files",
    code: "code command",
    secret: "key secret token password",
    text: "text"
};
function search(list, query) {
    const words = String(query || "").toLowerCase().split(/\s+/).filter(w => w !== "");
    if (words.length === 0)
        return list;
    return list.filter(e => {
        const hay = [e.kind === "secret" ? "" : (e.text || ""), e.from || "", KIND_WORDS[e.kind] || "", e.kind === "file" ? fileNames(e.text).join(" ") : ""].join(" ").toLowerCase();
        return words.every(w => hay.indexOf(w) >= 0);
    });
}

// The day an instant falls on, as a number of days, in local time.
function dayOf(ms) {
    const d = new Date(ms);
    return Math.floor((ms - d.getTimezoneOffset() * 60000) / 86400000);
}
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
function clock(ms) {
    const d = new Date(ms);
    return String(d.getHours()).padStart(2, "0") + ":" + String(d.getMinutes()).padStart(2, "0");
}
// How long ago, as a row says it: "now", "4 min", "09:12", "23 Dec".
function age(at, now) {
    const s = Math.max(0, now - at) / 1000;
    if (s < 60)
        return "now";
    if (s < 3600 && dayOf(at) === dayOf(now))
        return Math.floor(s / 60) + " min";
    const days = dayOf(now) - dayOf(at);
    if (days <= 1)
        return clock(at);
    const d = new Date(at);
    return d.getDate() + " " + MONTHS[d.getMonth()];
}
// The section an entry falls in.
function section(at, now) {
    if (now - at < 5 * 60 * 1000)
        return "Just now";
    const days = dayOf(now) - dayOf(at);
    return days <= 0 ? "Today" : days === 1 ? "Yesterday" : "Earlier";
}
// The rows a list shows: a head before each section, then its entries.
function rows(list, now) {
    const out = [];
    let last = "";
    for (const e of list) {
        const s = section(e.at, now);
        if (s !== last) {
            out.push({ head: s });
            last = s;
        }
        out.push({ entry: e });
    }
    return out;
}

// A picture's kind as people say it: "PNG", "JPEG".
const PICTURES = { "image/png": "PNG", "image/jpeg": "JPEG", "image/gif": "GIF", "image/webp": "WebP", "image/bmp": "BMP" };
function pictureKind(mime) {
    return PICTURES[mime] || "Picture";
}

// "412 KB".
function size(bytes) {
    if (bytes < 1024)
        return bytes + " B";
    if (bytes < 1024 * 1024)
        return Math.round(bytes / 1024) + " KB";
    return (bytes / 1024 / 1024).toFixed(1) + " MB";
}
// How many are kept, said plainly.
function kept(n, paused) {
    if (paused)
        return "Paused: nothing new is kept";
    return n === 0 ? "Nothing kept yet" : n === 1 ? "1 kept on this computer" : n + " kept on this computer";
}
