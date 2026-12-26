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
//
// ADR 0334: the words in the languages people get codes in, not English
// alone (Persian and Arabic first, and the larger European and Asian
// ones), and the digits as they are written there: Persian, Arabic and
// full-width digits are read as the plain 0 to 9 (U+06F0, U+0660, U+FF10
// onwards), and the
// code copied is always the plain digits a sign-in field takes. A number
// a word names as something else (a parcel's tracking code, a national
// or postal code, an order) is never offered.
var CODE_WORDS = new RegExp([
    // English.
    "verification code", "security code", "login code", "sign-in code", "one-time (?:pass)?code",
    "one-time password", "passcode", "confirmation code", "auth(?:entication)? code", "\\bOTP\\b", "\\bPIN\\b", "\\b2FA\\b", "\\bcode\\b",
    // Persian and Arabic: "code" with either kaf, and "ramz" (a bank's
    // dynamic password is "ramz-e pouya"), as escapes: the shell's own text
    // is English (ADR 0190).
    "\u06A9\u062F", "\u0643\u062F", "\u0631\u0645\u0632", "\u0643\u0648\u062F",
    // German, Dutch and Scandinavian compounds, only those that mean a
    // code to type (never any word ending in -code: Xcode, Unicode, a
    // barcode are not one), and Turkish and Polish kod.
    "\\b(?:verifizierungs|bestätigungs|sicherheits|authentifizierungs|anmelde|einmal|login|verificatie|bevestigings|beveiligings|inlog|eenmalige ?)code\\b",
    "\\b(?:verifierings|bekräftelse|engångs|säkerhets|bekreftelses|engangs|sikkerhets|sikkerheds|bekræftelses|verifikations|login)kod(?:e|en)?\\b",
    "\\b[Kk]od(?:e|en|u|unuz|unuzu)?\\b",
    // Spanish, Portuguese, Italian, French (the word "code" itself is above).
    "c[óo]digo", "\\bcodice\\b",
    // Russian and the Cyrillic ones.
    "код", "пароль",
    // Chinese, Japanese, Korean.
    "验证码", "驗證碼", "校验码", "动态码", "认证码", "コード", "確認番号", "認証番号", "인증번호", "인증 번호", "인증코드"
].join("|"), "gi");

// Words that name a number as something other than a code to type, as
// whole words: in Persian tracking, follow-up, national (only as "code" or
// "number" of it: Bank Melli is a bank), postal, order, parcel, bill,
// subscription; and the English ones (only "national id", never National
// Bank; "order", never "border").
var NOT_A_CODE = /(\u0631\u0647\u06AF\u06CC\u0631\u06CC|\u067E\u06CC\u06AF\u06CC\u0631\u06CC|(?:\u06A9\u062F|\u0634\u0645\u0627\u0631\u0647)\s*\u0645\u0644\u06CC|\u067E\u0633\u062A\u06CC|\u0633\u0641\u0627\u0631\u0634|\u0645\u0631\u0633\u0648\u0644\u0647|\u0642\u0628\u0636|\u0627\u0634\u062A\u0631\u0627\u06A9|\b(?:tracking|postal|post ?code|zip|order|bill|billing|invoice|reference|ref|parcel|shipment|customer|national (?:id|code|number|insurance))\b)/gi;

// Persian card, account and amount; Persian and Arabic rial, toman.
var NOT_A_NUMBER_BEFORE = /(\u06A9\u0627\u0631\u062A|\u062D\u0633\u0627\u0628|\u0645\u0628\u0644\u063A|card|account|ending(?: in)?|amount|\*{2,}|[x×]{2,}|[$€£])\s*[:：]?\s*$/i;
var NOT_A_NUMBER_AFTER = /^\s*(\u0631\u06CC\u0627\u0644|\u062A\u0648\u0645\u0627\u0646|\u0631\u064A\u0627\u0644|rial|toman|usd|eur|dollars?|[$€£]|:\d\d)/i;

// Persian, Arabic and full-width digits as the plain digits 0 to 9.
function asciiDigits(text) {
    return String(text).replace(/[\u06F0-\u06F9\u0660-\u0669\uFF10-\uFF19]/g, function (d) {
        var c = d.charCodeAt(0);
        return String.fromCharCode(48 + (c >= 0xFF10 ? c - 0xFF10 : c >= 0x06F0 ? c - 0x06F0 : c - 0x0660));
    });
}

// Every match of `re` in `s` as [start, end].
function spans(re, s) {
    var out = [];
    var m;
    re.lastIndex = 0;
    while ((m = re.exec(s)) !== null) {
        if (m[0] === "") { re.lastIndex++; continue; }
        out.push([m.index, m.index + m[0].length]);
    }
    return out;
}

// Whether the word at `at` is the end of a longer word of its own script
// (the Persian and Russian words for barcode end in theirs): the letters
// of that script just before it (Arabic-script letters and the zero-width
// non-joiner, or Cyrillic letters). The Arabic article and the
// prepositions joined to it are not such a word: al-ramz, bil-kod and
// lil-ramz are the word itself ("\u0627\u0644\u0631\u0645\u0632: 482913").
var ARABIC_ARTICLE = ["\u0627\u0644", "\u0628\u0627\u0644", "\u0648\u0627\u0644", "\u0641\u0627\u0644", "\u0643\u0627\u0644", "\u0644\u0644", "\u0648\u0628\u0627\u0644", "\u0641\u0628\u0627\u0644"];
var ARTICLE_MAX = ARABIC_ARTICLE.reduce(function (m, a) { return Math.max(m, a.length); }, 0);
function insideWord(s, at) {
    var arabic = function (x) { return (x >= 0x0620 && x <= 0x064A) || (x >= 0x066E && x <= 0x06D3) || (x >= 0x06FA && x <= 0x06FF) || x === 0x200C; };
    var cyrillic = function (x) { return x >= 0x0400 && x <= 0x04FF; };
    var c = s.charCodeAt(at);
    var same = arabic(c) ? arabic : (cyrillic(c) ? cyrillic : null);
    if (!same) return false;
    // Back at most one letter past the longest article form: a longer run
    // is a longer word whatever it holds, so the walk never grows with
    // the text (one word of 20,000 code words is read at once).
    var from = at;
    while (from > 0 && at - from <= ARTICLE_MAX && same(s.charCodeAt(from - 1))) from--;
    if (from === at) return false;
    if (at - from > ARTICLE_MAX) return true;
    return !(same === arabic && ARABIC_ARTICLE.indexOf(s.slice(from, at)) >= 0);
}

// In `list`, sorted by its field `f`: the last index whose field is at
// most `v` (-1 when none), and the first whose field is at least `v`.
function lastAtMost(list, f, v) {
    var lo = 0, hi = list.length - 1, at = -1;
    while (lo <= hi) {
        var mid = (lo + hi) >> 1;
        if (list[mid][f] <= v) { at = mid; lo = mid + 1; } else hi = mid - 1;
    }
    return at;
}
function firstAtLeast(list, f, v) {
    var lo = 0, hi = list.length;
    while (lo < hi) {
        var mid = (lo + hi) >> 1;
        if (list[mid][f] < v) lo = mid + 1; else hi = mid;
    }
    return lo;
}

// ADR 0334: each number is named by the words of its own sentence (the
// summary is a sentence of its own, so a sender's name never names the
// body's numbers): by the nearest naming words before it, else the
// nearest after it ("G-482913 is your code"). It is a code only when
// those are code words, within 40 characters. A code word in a phrase
// that names something else ("tracking code", "national code") names
// that, not a code.
function codes(summary, body) {
    var text = asciiDigits(plain(summary) + "\n" + plain(body));
    var out = [];
    var sentences = text.split(/[\n.!?\u061F\u3002\uFF01\uFF1F]+/);
    // A sentence that is only a code's name, with no number in it (a
    // summary "Security code", a line "Your verification code is:"), heads
    // the next sentence when that one names nothing: the code on the line
    // below its label is its code.
    var headed = false;
    for (var si = 0; si < sentences.length && out.length < 2; si++) {
        // Spaces as one: a run of them (a laid-out message, "Tracking
        // code") is one gap, so two words are next to each other whatever
        // the spaces between, and that is read without scanning the run.
        var s = sentences[si].replace(/\s+/g, " ");
        var nots = spans(NOT_A_CODE, s);
        var words = spans(CODE_WORDS, s);
        var names = [];   // [start, end, isCode]
        // The naming words, both lists sorted and each without overlaps:
        // one pass with a pointer finds the naming word before each code
        // word and the one at or after it, so a long body costs a line's
        // time per word, never words times naming words.
        var p = 0;
        for (var w = 0; w < words.length; w++) {
            var a = words[w][0], b = words[w][1];
            // Inside a longer word of its own script it is not the word
            // ("barcode" in Persian and Russian ends in theirs).
            if (insideWord(s, a)) continue;
            if (/^Code$/.test(s.slice(a, b))) {
                var before = s.slice(Math.max(0, a - 24), a);
                if (/[A-Z][A-Za-z0-9]*\s+$/.test(before) && !/\b(?:[Yy]our|[Tt]he|[Uu]se|[Ee]nter|Ihr|Ihren|Dein|Deinen|Votre|Ton|Su|Tu|Seu|Il|Le|Uw|Je|Din)\s+$/.test(before)) continue;
            }
            while (p < nots.length && nots[p][1] <= a) p++;
            // Its own phrase: a naming word touching it, with only spaces
            // between ("tracking code", "national code"), or overlapping it.
            var pb = p > 0 ? nots[p - 1] : null;
            var pn = p < nots.length ? nots[p] : null;
            // (With spaces as one, "touching" is no gap or a single space.)
            var named = (pb !== null && (a === pb[1] || (a - pb[1] === 1 && s.charAt(pb[1]) === " ")))
                || (pn !== null && pn[0] < b)
                || (pn !== null && (pn[0] === b || (pn[0] - b === 1 && s.charAt(b) === " ")));
            names.push([a, b, !named]);
        }
        for (var k = 0; k < nots.length; k++) names.push([nots[k][0], nots[k][1], false]);
        if (s.trim() !== "") {
            // The next heading comes from this sentence's own words only:
            // a heading carried in serves one sentence and is not renewed.
            var heads = names.length > 0 && names.every(function (n) { return n[2]; }) && !/\d/.test(s);
            if (headed && names.length === 0)
                names.push([0, 0, true]);
            headed = heads;
        }
        if (!names.some(function (n) { return n[2]; })) continue;
        var byEnd = names.slice().sort(function (x, y) { return x[1] - y[1]; });
        var byStart = names.slice().sort(function (x, y) { return x[0] - y[0]; });
        var re = /(?:^|[^A-Za-z0-9-])((?:[A-Z]-)?\d{3}[ -]\d{3}|(?:[A-Z]-)?\d{4,8}|(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8})(?![A-Za-z0-9])/g;
        var c;
        while ((c = re.exec(s)) !== null && out.length < 2) {
            var raw = c[1];
            var from = c.index + c[0].length - raw.length;
            var to = from + raw.length;
            // A number the words beside it name: a card's last digits, an
            // amount, a time ("card 5678", "**5678", "20000 rials").
            if (NOT_A_NUMBER_BEFORE.test(s.slice(Math.max(0, from - 14), from)) || NOT_A_NUMBER_AFTER.test(s.slice(to, to + 10))) continue;
            var pi = lastAtMost(byEnd, 1, from);
            var ni = firstAtLeast(byStart, 0, to);
            var prev = pi >= 0 ? byEnd[pi] : null;
            var next = ni < byStart.length ? byStart[ni] : null;
            var by = prev && from - prev[1] <= 40 ? prev : (next && next[0] - to <= 40 ? next : null);
            if (!by || !by[2]) continue;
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
// An app the person muted (ADR 0225) holds its cards too ("muted"): they go
// straight to the centre, still counted; a critical one still shows.
function quietReason(row, state) {
    if (row.urgency === 2) return "";
    if (state.muted && row.app !== undefined && isMuted(state.muted, row.app)) return "muted";
    if (state.dnd) return "dnd";
    if (state.scheduleOn && inWindow(state.now, minutesOf(state.from), minutesOf(state.to))) return "quiet hours";
    if (state.fullscreen) return "full screen";
    return "";
}

// How long a card stays (ms); 0 is until dismissed. ADR 0335: a card
// stays until it is closed (a right click, its close button, its action,
// or the sender closing it), so a message is never gone before it was
// read. Only a card its sender marks transient (a passing note it asks
// not to be kept: a track change, a volume step) goes by itself: after
// its sender's time, kept between 2 and 30 s, or long enough to read:
// 5 s, and 50 ms more per character past 60, up to 12 s.
function timeoutFor(row) {
    if (!row.transient || row.urgency === 2) return 0;
    if (row.expire > 0) return Math.max(2000, Math.min(30000, row.expire));
    var len = plain(row.summary).length + plain(row.body).length;
    return Math.min(12000, 5000 + Math.max(0, len - 60) * 50);
}

// ADR 0335: the cards in the corner as decks, one per app, newest first:
// `rows` are the showing cards' rows, newest first ({ key, app }). An app
// keeps its cards together in the order they came, and the decks stand in
// the order of their newest card. A deck of more than two cards is laid
// one on another (`stacked`) until the pointer opens it.
function decks(rows) {
    var out = [];
    // No prototype: an app named "constructor" or "toString" is an app.
    var at = Object.create(null);
    for (var i = 0; i < (rows || []).length; i++) {
        var r = rows[i];
        if (!r) continue;
        var app = String(r.app || "");
        if (at[app] === undefined) {
            at[app] = out.length;
            out.push({ app: app, keys: [] });
        }
        out[at[app]].keys.push(r.key);
    }
    for (var j = 0; j < out.length; j++) out[j].stacked = out[j].keys.length > 2;
    return out;
}

// ADR 0335: whether words read right to left: their first letter decides.
// Only letters have a direction here: digits (the Persian and Arabic ones
// too), punctuation, marks and spaces decide nothing, so a code in Persian
// digits followed by "is your code" is English. A right-to-left letter is Hebrew, Arabic-script
// (Persian, Arabic, Urdu...), Syriac or Thaana; a left-to-right one is a
// letter of the Latin, Greek, Cyrillic, Armenian, Georgian, Indic, Thai
// and Lao, Hangul, kana or CJK scripts. Marks and punctuation inside those
// blocks (the Syriac vowel marks and its superscript alaph, the kana voicing
// marks and middle dot) are not letters (ADR 0336). A card writes right-to-left words
// from the right, in the Persian type.
function rtlLetter(c) {
    return (c >= 0x05D0 && c <= 0x05EA) || (c >= 0x05EF && c <= 0x05F2)
        || (c >= 0x0620 && c <= 0x064A) || c === 0x066E || c === 0x066F || (c >= 0x0671 && c <= 0x06D3) || c === 0x06D5
        || c === 0x06E5 || c === 0x06E6 || c === 0x06EE || c === 0x06EF || (c >= 0x06FA && c <= 0x06FC) || c === 0x06FF
        || c === 0x0710 || (c >= 0x0712 && c <= 0x072F) || (c >= 0x074D && c <= 0x07A5) || c === 0x07B1
        || (c >= 0x0860 && c <= 0x086A) || (c >= 0x08A0 && c <= 0x08C9)
        || (c >= 0xFB1D && c <= 0xFB4F && c !== 0xFB1E && c !== 0xFB29) || (c >= 0xFB50 && c <= 0xFD3D) || (c >= 0xFD50 && c <= 0xFDFB) || (c >= 0xFE70 && c <= 0xFEFC);
}
function ltrLetter(c) {
    return (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c === 0xAA || c === 0xB5 || c === 0xBA
        || (c >= 0xC0 && c <= 0x024F && c !== 0xD7 && c !== 0xF7) || (c >= 0x0250 && c <= 0x02AF)
        || (c >= 0x0370 && c <= 0x03FF && c !== 0x037E && c !== 0x0387) || (c >= 0x0400 && c <= 0x0482) || (c >= 0x048A && c <= 0x052F)
        || (c >= 0x0531 && c <= 0x0587)
        || (c >= 0x0904 && c <= 0x0939) || (c >= 0x0958 && c <= 0x0961) || (c >= 0x0985 && c <= 0x09B9) || (c >= 0x0A05 && c <= 0x0A39) || (c >= 0x0A85 && c <= 0x0AB9) || (c >= 0x0B05 && c <= 0x0B39) || (c >= 0x0B85 && c <= 0x0BB9) || (c >= 0x0C05 && c <= 0x0C39) || (c >= 0x0C85 && c <= 0x0CB9) || (c >= 0x0D05 && c <= 0x0D3A) || (c >= 0x0D85 && c <= 0x0DC6)
        || (c >= 0x0E01 && c <= 0x0E30) || (c >= 0x0E81 && c <= 0x0EB0)
        || (c >= 0x10A0 && c <= 0x10FF) || (c >= 0x1100 && c <= 0x11FF) || (c >= 0x1E00 && c <= 0x1FFF)
        || (c >= 0x3041 && c <= 0x3096) || (c >= 0x309D && c <= 0x309F) || (c >= 0x30A1 && c <= 0x30FA) || (c >= 0x30FC && c <= 0x30FF) || (c >= 0x3400 && c <= 0x4DBF) || (c >= 0x4E00 && c <= 0x9FFF) || (c >= 0xAC00 && c <= 0xD7AF) || (c >= 0xF900 && c <= 0xFAFF);
}
function rtl(text) {
    var t = plain(text);
    for (var i = 0; i < t.length; i++) {
        var c = t.charCodeAt(i);
        if (rtlLetter(c)) return true;
        if (ltrLetter(c)) return false;
    }
    return false;
}

// ADR 0335: a list model made to hold `items` in that order with as few
// changes as can be: an item already there (the same `role` value) moves
// to its place and keeps its delegate, so a card being answered is never
// made again because another card came, went or changed. Other roles are
// set only where they differ. `model` is a QML ListModel (count, get,
// move, insert, remove, setProperty); every item has every role.
function syncList(model, items, role) {
    for (var i = 0; i < items.length; i++) {
        var want = items[i];
        var at = -1;
        for (var j = i; j < model.count; j++) {
            if (model.get(j)[role] === want[role]) { at = j; break; }
        }
        if (at < 0) {
            model.insert(i, want);
            continue;
        }
        if (at !== i) model.move(at, i, 1);
        var have = model.get(i);
        for (var k in want) {
            if (k !== role && have[k] !== want[k]) model.setProperty(i, k, want[k]);
        }
    }
    if (model.count > items.length) model.remove(items.length, model.count - items.length);
}

// ADR 0336: how one deck lies. `heights` are its cards' own heights,
// newest first; `room` the most it may take; `gap` between cards; `line`
// the height of its "N more" line; `peek` how much of each card behind
// shows when closed; `reply` the card whose reply has the keys, or -1.
// Closed, the newest is in front and two edges show behind it. Otherwise
// the cards that fit lie one after another, newest first; when not all
// fit, the line goes at the far end and the card being answered is kept
// (`keep`), the cards before it giving way. No card is drawn taller than
// the room leaves it (`sizes`), so the deck never passes its room.
// Returns {fits, keep, shown, offsets, sizes, height, overflows}.
function deckLayout(o) {
    var h = o.heights || [];
    var n = h.length;
    var i, out = { fits: n, keep: -1, shown: [], offsets: [], sizes: [], height: 0, overflows: false };
    if (n === 0) return out;
    if (o.closed) {
        for (i = 0; i < n; i++) {
            out.shown.push(true);
            out.offsets.push(Math.min(i, 2) * o.peek);
            out.sizes.push(h[0]);
        }
        out.height = h[0] + (Math.min(n, 3) - 1) * o.peek;
        return out;
    }
    var count = function (space) {
        var y = 0, k = 0;
        for (var j = 0; j < n; j++) {
            var need = h[j] + (j > 0 ? o.gap : 0);
            if (y + need > space) break;
            y += need;
            k++;
        }
        return k;
    };
    var full = 0;
    for (i = 0; i < n; i++) full += h[i] + (i > 0 ? o.gap : 0);
    var fits = n, keep = -1;
    if (full > o.room) {
        var space = o.room - o.line - o.gap;
        var k = count(space);
        if (o.reply >= 0 && o.reply < n && o.reply >= k) {
            keep = o.reply;
            fits = Math.min(count(space - h[keep] - o.gap), keep);
        } else {
            fits = Math.max(1, k);
        }
    }
    var shownCount = 0;
    for (i = 0; i < n; i++) {
        out.shown.push(i < fits || i === keep);
        if (out.shown[i]) shownCount++;
    }
    out.overflows = shownCount < n;
    // The most the shown cards may take, and each one's size within it.
    var limit = o.room - (out.overflows ? o.line + o.gap : 0);
    var used = 0, last = -1;
    for (i = 0; i < n; i++) {
        if (!out.shown[i]) { out.sizes.push(h[i]); continue; }
        var room = Math.max(0, limit - used - (last >= 0 ? o.gap : 0));
        out.sizes.push(Math.min(h[i], room));
        used += (last >= 0 ? o.gap : 0) + out.sizes[i];
        last = i;
    }
    var y = 0, at = 0;
    for (i = 0; i < n; i++) {
        if (out.shown[i]) {
            out.offsets.push(y);
            at = y;
            y += out.sizes[i] + o.gap;
        } else {
            out.offsets.push(at);
        }
    }
    out.fits = fits;
    out.keep = keep;
    out.height = used + (out.overflows ? o.gap + o.line : 0);
    return out;
}

// ADR 0336: which decks the corner draws. `heights` in the order they are
// placed (the one that leads first, then from the bar outward): the lead
// at its laid-out height, the others at rest. As many as fit `avail`, the
// lead always. Returns how many.
function drawnCount(heights, avail, spacing) {
    var used = 0, k = 0;
    for (var i = 0; i < heights.length; i++) {
        var need = heights[i] + (k > 0 ? spacing : 0);
        if (k > 0 && used + need > avail) break;
        used += need;
        k++;
    }
    return k;
}

// ADR 0336: the room the line to the centre needs, kept free whenever it
// may show: when decks wait past the three, or when the decks at their
// natural heights (`naturals`: open or two-card decks whole, a closed one
// at rest) do not all fit `avail`. It never depends on what is drawn.
function lineReserve(naturals, waiting, avail, line, spacing) {
    var total = 0;
    for (var i = 0; i < naturals.length; i++) total += naturals[i] + (i > 0 ? spacing : 0);
    return waiting > 0 || total > avail ? line : 0;
}

// The history kept to `max` rows, newest first, and the cards left
// showing: a card whose row left the history leaves the corner with it
// (it could no longer be drawn, yet would still be counted). `gone` are
// the keys that left.
function trimRows(rows, cards, max) {
    var kept = rows.slice(0, max);
    var gone = rows.slice(max).map(function (r) { return r.key; });
    if (gone.length === 0) return { rows: kept, cards: cards, gone: gone };
    var left = Object.create(null);
    for (var i = 0; i < gone.length; i++) left[gone[i]] = true;
    return { rows: kept, cards: cards.filter(function (k) { return !left[k]; }), gone: gone };
}

// ------------------------------------------------------------ the centre

// The same words from the same app within 3 s: one card, not a pile (a web
// app open in two tabs sends each reminder twice).
function sameAs(a, b) {
    return !!a && !!b && a.app === b.app && a.summary === b.summary && a.body === b.body && Math.abs(a.time - b.time) < 3000;
}

// Rows (newest first) as groups by app, newest group first:
// [{ app, rows, unread, critical }]. A critical notification always comes
// first (ADR 0225): first in its group, and its group before the others;
// otherwise the order is kept.
function groups(rows) {
    var order = [], by = {};
    for (var i = 0; i < rows.length; i++) {
        var r = rows[i];
        var k = r.app || "Notification";
        if (!by[k]) { by[k] = { app: k, rows: [], unread: 0, critical: false }; order.push(k); }
        by[k].rows.push(r);
        if (!r.read) by[k].unread++;
        if (r.urgency === 2) by[k].critical = true;
    }
    var out = order.map(function (k) {
        var g = by[k];
        g.rows = criticalFirst(g.rows);
        return g;
    });
    return out.filter(function (g) { return g.critical; }).concat(out.filter(function (g) { return !g.critical; }));
}

// Critical rows first, each part in the order it came (ADR 0225).
function criticalFirst(rows) {
    var hot = [], rest = [];
    for (var i = 0; i < rows.length; i++) (rows[i].urgency === 2 ? hot : rest).push(rows[i]);
    return hot.concat(rest);
}

// ------------------------------------------------------------ what matters (ADR 0225)

// The one notification the centre names under its count: the newest
// unread critical one, else the newest unread one from an app that is not
// muted, else the newest unread one; null when nothing is unread.
function headlineRow(rows, muted) {
    var unread = [];
    for (var i = 0; i < rows.length; i++) if (!rows[i].read) unread.push(rows[i]);
    if (unread.length === 0) return null;
    for (var j = 0; j < unread.length; j++) if (unread[j].urgency === 2) return unread[j];
    for (var k = 0; k < unread.length; k++) if (!isMuted(muted || [], unread[k].app)) return unread[k];
    return unread[0];
}

// A notification said in words, on one line: its summary, and the start of
// its body when that is short ("Battery low, 12% left"). The body alone
// when there is no summary; a long body is left to the row.
function sayRow(row) {
    if (!row) return "";
    var summary = plain(row.summary).replace(/\s+/g, " ").trim();
    var first = plain(row.body).split("\n")[0].replace(/\s+/g, " ").trim();
    if (summary === "") return first.length <= 60 ? first : first.slice(0, 59).trim() + "…";
    if (first === "" || first.length > 40 || first === summary) return summary;
    return summary + (/[.,:;!?]$/.test(summary) ? " " : ", ") + first;
}

// The line under the count: the headline notification in words, "" when
// nothing is unread.
function headline(rows, muted) {
    return sayRow(headlineRow(rows, muted));
}

// ------------------------------------------------------------ muted apps (ADR 0225)

function isMuted(muted, app) {
    return !!muted && muted.indexOf(app || "Notification") >= 0;
}

// The muted list with `app` turned: added when it was not there, taken out
// when it was. A new list, sorted, never a duplicate or an empty name.
function toggleMuted(muted, app) {
    var name = String(app || "Notification");
    var out = (muted || []).filter(function (a) { return typeof a === "string" && a !== "" && a !== name; });
    if (!isMuted(muted, name)) out.push(name);
    out.sort();
    return out.filter(function (a, i) { return out.indexOf(a) === i; });
}

// ------------------------------------------------------------ do not disturb until (ADR 0225)

// When do not disturb ends, in ms since the epoch, for a choice made at
// `now` (ms): "hour" one hour on; "morning" at the next 07:00, or at the
// next end of the quiet hours when they are on; "on" 0 (until turned off);
// "off" -1.
function dndEnd(choice, now, quiet) {
    if (choice === "hour") return now + 3600000;
    if (choice === "morning") {
        var at = quiet && quiet.on && minutesOf(quiet.to) >= 0 ? minutesOf(quiet.to) : 7 * 60;
        var d = new Date(now);
        var end = new Date(d.getFullYear(), d.getMonth(), d.getDate(), Math.floor(at / 60), at % 60, 0, 0);
        if (end.getTime() <= now) end = new Date(d.getFullYear(), d.getMonth(), d.getDate() + 1, Math.floor(at / 60), at % 60, 0, 0);
        return end.getTime();
    }
    if (choice === "on") return 0;
    return -1;
}

// What the do not disturb row says: "Off", "On" (until turned off) or
// "Until 18:05" (24 h, local).
function dndLabel(on, until) {
    if (!on) return "Off";
    if (!(until > 0)) return "On";
    var d = new Date(until);
    return "Until " + (d.getHours() < 10 ? "0" : "") + d.getHours() + ":" + (d.getMinutes() < 10 ? "0" : "") + d.getMinutes();
}

// Which chip is lit: "off", "on", or the timed choice that is running.
function dndChoice(on, until, choice) {
    if (!on) return "off";
    return until > 0 && (choice === "hour" || choice === "morning") ? choice : "on";
}

// ------------------------------------------------------------ pictures (ADR 0225)

// A picture a row may draw: a file:// or image:// source as Quickshell
// gives it, or an absolute path made a file:// one. Never a network
// address, never one with control characters or quotes; "" otherwise.
function safeImage(raw) {
    var s = String(raw || "");
    if (s.length === 0 || s.length > 4096) return "";
    if (/[\x00-\x1f\x7f"'<>\\`]/.test(s)) return "";
    if (s.charAt(0) === "/") return "file://" + s;
    if (/^file:\/\/\//.test(s) || /^image:\/\/[A-Za-z0-9._-]+\//.test(s)) return s;
    return "";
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
