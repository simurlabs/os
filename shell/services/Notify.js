.pragma library

// Notifications (ADR 0194): what a card may draw from a sender, whether it
// shows now, what it offers, and how the centre groups and keeps it. Pure
// functions: services/Notifications.qml hands them plain rows, and
// tests/shell_notifications_test.sh runs them with node.
//
// A row: { key, app, summary, body (markup as sent), urgency (0 low,
// 1 normal, 2 critical), time (ms), transient, expire (ms or -1) }.

var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

// ------------------------------------------------------------ text

// Senders escape their markup ("Tom &amp; Jerry"), and relays escape it
// again: decode up to three times, never more.
function decodeEntities(text) {
    var s = String(text === undefined || text === null ? "" : text);
    for (var i = 0; i < 3; i++) {
        var next = s.replace(/&(amp|lt|gt|quot|apos|#39|#x27|#(\d{1,6}));/g, function (whole, name, num) {
            if (num) {
                var c = parseInt(num, 10);
                return c > 31 && c < 0x110000 && c !== 127 ? String.fromCodePoint(c) : "";
            }
            return { amp: "&", lt: "<", gt: ">", quot: "\"", apos: "'", "#39": "'", "#x27": "'" }[name];
        });
        if (next === s) break;
        s = next;
    }
    return s;
}

function escapeHtml(text) {
    return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

// A link a click may follow: http or https to a plain host, no user name in
// it, no spaces, quotes, backslashes or control characters, at most 2048
// characters. Everything else stays text.
function safeUrl(raw) {
    var u = String(raw || "");
    if (u.length === 0 || u.length > 2048) return "";
    if (/[\x00-\x20\x7f-\x9f"'<>\\`]/.test(u)) return "";
    var m = /^(https?):\/\/([A-Za-z0-9.-]+)(:\d{1,5})?([/?#].*)?$/.exec(u);
    if (!m) return "";
    var host = m[2];
    if (host.indexOf("..") >= 0 || host.charAt(0) === "." || host.charAt(0) === "-") return "";
    return u;
}

// The body as a card draws it (Qt's StyledText): everything escaped, then
// only <b>, <i>, <u>, <br> and <a href> to a safe link put back. Anything
// else ("<3", "<script>") is shown as the text it is.
function bodyHtml(markup) {
    var s = escapeHtml(decodeEntities(markup));
    s = s.replace(/&lt;(\/?)(b|i|u)&gt;/gi, function (w, close, tag) { return "<" + close + tag.toLowerCase() + ">"; });
    s = s.replace(/&lt;br\s*\/?&gt;/gi, "<br>");
    s = s.replace(/&lt;a\s+href=&quot;([^&]*(?:&amp;[^&]*)*)&quot;\s*&gt;([\s\S]*?)&lt;\/a&gt;/gi, function (w, href, label) {
        var url = safeUrl(href.replace(/&amp;/g, "&"));
        return url !== "" ? "<a href=\"" + escapeHtml(url) + "\">" + label + "</a>" : label;
    });
    // A tag left open would run on into the next card's text.
    ["b", "i", "u"].forEach(function (t) {
        var open = (s.match(new RegExp("<" + t + ">", "g")) || []).length;
        var shut = (s.match(new RegExp("</" + t + ">", "g")) || []).length;
        for (var i = shut; i < open; i++) s += "</" + t + ">";
    });
    return s.replace(/\r?\n/g, "<br>");
}

// The body as words, for a screen reader, the search and the history.
function plain(markup) {
    return decodeEntities(String(markup || "").replace(/<br\s*\/?>/gi, "\n").replace(/<[^>]*>/g, "")).trim();
}

// ------------------------------------------------------------ what it offers

// A code is a code only next to a word that says so, and only as a code
// looks: 4 to 8 digits ("482913"), or two groups of 3 ("482 913",
// "482-913"), or letters and digits mixed (6 to 8, at least one of each).
// A number with no such word near it (an order, a port, "412 passed") is
// never offered: a wrong guess is worse than none. "VS Code" and other
// names ending in a capital "Code" are names, not a code.
var CODE_WORDS = /(verification code|security code|login code|sign-in code|one-time (?:pass)?code|passcode|confirmation code|auth(?:entication)? code|\bOTP\b|\bPIN\b|\bcode\b)/gi;

function codes(summary, body) {
    var text = plain(summary) + "\n" + plain(body);
    var out = [];
    var m;
    CODE_WORDS.lastIndex = 0;
    while ((m = CODE_WORDS.exec(text)) !== null) {
        var at = m.index;
        var word = m[0];
        if (/^Code$/.test(word)) {
            var before = text.slice(Math.max(0, at - 24), at);
            if (/[A-Z][A-Za-z0-9]*\s+$/.test(before) && !/\b(?:[Yy]our|[Tt]he|[Uu]se|[Ee]nter)\s+$/.test(before)) continue;
        }
        var near = text.slice(Math.max(0, at - 40), Math.min(text.length, at + word.length + 40));
        var re = /(?:^|[^A-Za-z0-9-])((?:[A-Z]-)?\d{3}[ -]\d{3}|(?:[A-Z]-)?\d{4,8}|(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8})(?![A-Za-z0-9])/g;
        var c;
        while ((c = re.exec(near)) !== null) {
            var raw = c[1];
            var val = raw.replace(/^[A-Z]-/, "").replace(/[ -]/g, "");
            // A year next to the word is a date, not a code.
            if (/^(19|20)\d\d$/.test(val)) continue;
            if (out.indexOf(val) < 0) out.push(val);
        }
    }
    return out.slice(0, 2);
}

// ------------------------------------------------------------ when it shows

// Minutes since midnight, from "HH:MM"; -1 when it is not a time.
function minutesOf(hhmm) {
    var m = /^(\d{1,2}):(\d{2})$/.exec(String(hhmm || ""));
    if (!m) return -1;
    var h = parseInt(m[1], 10), mi = parseInt(m[2], 10);
    return h < 24 && mi < 60 ? h * 60 + mi : -1;
}

// Is `now` (minutes since midnight) inside [from, to)? A window that
// crosses midnight (22:00 to 07:00) is honoured; from == to is no window.
function inWindow(now, from, to) {
    if (from < 0 || to < 0 || from === to) return false;
    return from < to ? (now >= from && now < to) : (now >= from || now < to);
}

// Why a row does not show as a card now: "" (it shows), "dnd" (do not
// disturb), "quiet hours" (the schedule) or "full screen" (an app fills the
// screen in use). A critical row always shows: it is the one that cannot
// wait. Held rows still go to the centre, unread.
function quietReason(row, state) {
    if (row.urgency === 2) return "";
    if (state.dnd) return "dnd";
    if (state.scheduleOn && inWindow(state.now, minutesOf(state.from), minutesOf(state.to))) return "quiet hours";
    if (state.fullscreen) return "full screen";
    return "";
}

// How long a card stays (ms); 0 is until dismissed. Critical stays. A
// sender's own timeout is kept between 2 and 30 s; otherwise long enough
// to read: 5 s, and 50 ms more per character past 60, up to 12 s.
function timeoutFor(row) {
    if (row.urgency === 2) return 0;
    if (row.expire > 0) return Math.max(2000, Math.min(30000, row.expire));
    var len = plain(row.summary).length + plain(row.body).length;
    return Math.min(12000, 5000 + Math.max(0, len - 60) * 50);
}

// ------------------------------------------------------------ the centre

// The same words from the same app within 3 s: one card, not a pile (a web
// app open in two tabs sends each reminder twice).
function sameAs(a, b) {
    return !!a && !!b && a.app === b.app && a.summary === b.summary && a.body === b.body && Math.abs(a.time - b.time) < 3000;
}

// Rows (newest first) as groups by app, newest group first:
// [{ app, rows, unread }].
function groups(rows) {
    var order = [], by = {};
    for (var i = 0; i < rows.length; i++) {
        var r = rows[i];
        var k = r.app || "Notification";
        if (!by[k]) { by[k] = { app: k, rows: [], unread: 0 }; order.push(k); }
        by[k].rows.push(r);
        if (!r.read) by[k].unread++;
    }
    return order.map(function (k) { return by[k]; });
}

// What the centre keeps across a restart: at most `max` rows, newest
// first, never a transient one and never one that carried a code (a code
// expires in minutes and does not belong on a disk).
function keep(rows, max) {
    var out = [];
    for (var i = 0; i < rows.length && out.length < max; i++) {
        var r = rows[i];
        if (r.transient || (r.codes && r.codes.length > 0)) continue;
        out.push({ key: r.key, app: r.app, icon: r.icon || "", summary: r.summary, body: r.body, urgency: r.urgency, time: r.time, read: !!r.read });
    }
    return out;
}

// When, said short: "now", "5m", "2h", "Yesterday", "Dec 14".
function ago(time, now) {
    var s = Math.floor((now - time) / 1000);
    if (s < 60) return "now";
    if (s < 3600) return Math.floor(s / 60) + "m";
    var then = new Date(time), today = new Date(now);
    var midnight = new Date(today.getFullYear(), today.getMonth(), today.getDate()).getTime();
    if (time >= midnight) return Math.floor(s / 3600) + "h";
    if (time >= midnight - 86400000) return "Yesterday";
    return MONTHS[then.getMonth()] + " " + then.getDate();
}

// The bar's count: "9+" past nine.
function countLabel(n) {
    return n > 9 ? "9+" : String(n);
}
