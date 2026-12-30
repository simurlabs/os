#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the node checks
# Notifications in the shell (ADR 0194), read from the files themselves:
#  - shell/services/Notify.js, run with node: what a card may draw from a
#    sender (only <b> <i> <u> <br> and safe links), the codes it offers to
#    copy (only next to a word that says "code"), when a card waits (do not
#    disturb, quiet hours, full screen; critical never waits), how long it
#    stays, the same message twice, groups, what is kept on disk;
#  - the shell owns the notification service and mako is only the fallback
#    D-Bus starts when the shell is not running;
#  - the centre is a panel with its key, its bar cell and its menu entry;
#  - the centre answers like every panel (ADR 0200, 0207);
#  - it says what matters, do not disturb ends by itself, an app can be
#    muted, and a notification's picture shows small (ADR 0225).
# Needs node and python3; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
tally() {
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            "FAIL "*) FAIL=$((FAIL + 1)); echo "$line" ;;
            *) echo "$line" ;;
        esac
    done
}

N=$ROOT/shell/services/Notify.js
tally < <(NOTIFY=$N node - <<'JS'
const fs = require("fs"), vm = require("vm");
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
let src;
try { src = fs.readFileSync(process.env.NOTIFY, "utf8"); }
catch (e) { console.log("FAIL 0194: shell/services/Notify.js exists"); process.exit(0); }
const ctx = {};
vm.createContext(ctx);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx);
const N = ctx;

// What a card draws.
ok("0194: bold, italic and line breaks are kept", N.bodyHtml("<b>Build</b> <i>done</i><br/>ok") === "<b>Build</b> <i>done</i><br>ok");
ok("0194: a script tag is shown as text", N.bodyHtml("<script>x()</script>") === "&lt;script&gt;x()&lt;/script&gt;");
ok("0194: an image tag is shown as text", N.bodyHtml('<img src="file:///etc/passwd">').indexOf("<img") < 0);
ok("0194: a heart stays a heart", N.bodyHtml("I <3 it") === "I &lt;3 it");
ok("0194: escaped twice is decoded twice", N.bodyHtml("Tom &amp;amp; Jerry") === "Tom &amp; Jerry");
ok("0194: an https link is a link", N.bodyHtml('<a href="https://example.org/a?b=1&amp;c=2">see</a>') === '<a href="https://example.org/a?b=1&amp;c=2">see</a>');
ok("0194: a file link is only its label", N.bodyHtml('<a href="file:///home/x">open</a>') === "open");
ok("0194: a javascript link is only its label", N.bodyHtml('<a href="javascript:alert(1)">x</a>') === "x");
ok("0194: a link with a user name in it is refused", N.safeUrl("https://user@evil.example/") === "");
ok("0194: a link with a quote is refused", N.safeUrl('https://a.example/"onmouseover') === "");
ok("0194: a plain https link passes", N.safeUrl("https://a.example:8443/x#y") === "https://a.example:8443/x#y");
ok("0194: an open bold is closed", N.bodyHtml("<b>loud") === "<b>loud</b>");
ok("0194: new lines become breaks", N.bodyHtml("a\nb") === "a<br>b");
ok("0194: the plain words drop the tags", N.plain("<b>Hi</b> there<br>you") === "Hi there\nyou");

// Codes.
const c = (s, b) => JSON.stringify(N.codes(s, b));
ok("0194: a verification code is offered", c("Sign in", "Your verification code is 482913") === '["482913"]');
ok("0194: a spaced code is offered as digits", c("Bank", "Use code 482 913 to sign in") === '["482913"]');
ok("0194: a G- code is offered without its prefix", c("", "G-482913 is your Google verification code") === '["482913"]');
ok("0194: a mixed code is offered", c("Security code", "A9F3K2") === '["A9F3K2"]');
ok("0194: a number with no code word is not offered", c("Tests", "412 passed, 3 failed") === "[]");
ok("0194: an order number is not a code", c("Shop", "Order 48291301 has shipped") === "[]");
ok("0194: VS Code's build number is not a code", c("VS Code", "Update 104512 is ready") === "[]");
ok("0194: a year next to the word is not a code", c("", "Your code of conduct for 2026") === "[]");
ok("0194: a PIN is offered", c("", "Your PIN: 7731") === '["7731"]');
ok("0194: at most two codes", N.codes("", "code 111111 code 222222 code 333333").length === 2);
// ADR 0334: codes in the languages people get them in, and their digits.
ok("0334: a bank's dynamic password in Persian digits", c("بانک ملت", "رمز پویا: ۴۸۲۹۱۳") === '["482913"]');
ok("0334: a Persian verification code", c("دیجی\u200cکالا", "کد تایید شما ۵۲۷۱۹۰ است") === '["527190"]');
ok("0334: کد تأیید with plain digits", c("", "کد تأیید: 123456") === '["123456"]');
ok("0334: an Arabic code in Arabic digits", c("", "رمز التحقق الخاص بك هو ٤٨٢٩١٣") === '["482913"]');
ok("0334: a parcel's tracking code is not a code", c("پست", "کد رهگیری ۱۲۳۴۵۶۷۸") === '[]');
ok("0334: a postal code is not a code", c("", "کد پستی ۱۲۳۴۵") === '[]');
ok("0334: a card's last four beside a dynamic password are not the code", c("بانک", "رمز پویا کارت ۵۶۷۸: ۴۸۲۹۱۳") === '["482913"]');
ok("0334: an amount beside the code is not the code", c("بانک", "رمز دوم پویا 482913 مبلغ 200000 ریال") === '["482913"]');
ok("0334: a card ending beside the code is not the code", c("Bank", "Your code for card ending 5678 is 482913") === '["482913"]');
ok("0334: German, one word", c("", "Ihr Bestätigungscode lautet 482913") === '["482913"]');
ok("0334: German, Ihr Code is a code (not a name)", c("", "Ihr Code: 482913") === '["482913"]');
ok("0334: Spanish", c("", "Tu código de verificación es 482913") === '["482913"]');
ok("0334: Portuguese", c("", "Seu código é 482913") === '["482913"]');
ok("0334: French", c("", "Votre code de vérification : 482913") === '["482913"]');
ok("0334: Italian", c("", "Il tuo codice è 482913") === '["482913"]');
ok("0334: Dutch", c("", "Uw verificatiecode is 482913") === '["482913"]');
ok("0334: Russian", c("", "Ваш код подтверждения: 482913") === '["482913"]');
ok("0334: Turkish", c("", "Doğrulama kodunuz: 482913") === '["482913"]');
ok("0334: a one-time password", c("", "Your one-time password is 48291302") === '["48291302"]');
ok("0334: Japanese, full-width digits", c("", "コード：４８２９１３") === '["482913"]');
ok("0334: Chinese", c("", "您的验证码是482913") === '["482913"]');
ok("0334: Korean", c("", "인증번호 [482913]") === '["482913"]');
ok("0334: an English tracking code is not a code", c("Shop", "Your tracking code 48291301") === '[]');
ok("0334: a tracking code laid out with many spaces or a tab is still not a code (Greptile on #393)", c("", "Tracking         code 123456") === "[]" && c("", "Tracking\t\tcode 123456") === "[]" && c("", "کد        رهگیری ۱۲۳۴۵۶۷۸") === "[]");
ok("0334: a code spaced out is still offered", c("", "Your code:      482   913") === '["482913"]');
ok("0334: a bank named Melli in the summary does not hide its code", c("بانک ملی", "رمز پویا: ۴۸۲۹۱۳") === '["482913"]');
ok("0334: National Bank in the words does not hide the code", c("Bank", "National Bank: your code is 482913") === '["482913"]');
ok("0334: VSCode is a name, not a code word", c("", "VSCode build 104512 is ready") === '[]');
ok("0334: Xcode is a name, not a code word", c("", "Xcode build 20250 is ready") === '[]');
ok("0334: a summary that names a code heads only the body's first sentence", c("Security code", "Sent at 10:00. Order 482913") === "[]" && c("Bank Melli", "482913") === "[]");
ok("0334: a code on the line below its label is offered (Greptile on #393)", c("Bank", "Your verification code is:\n482913") === '["482913"]' && c("", "کد تایید شما:\n۵۲۷۱۹۰") === '["527190"]');
ok("0334: a label heads only the next line, and only when it names nothing", c("", "Your verification code is:\nOrder 77881234") === "[]" && c("", "Your code expires in 5 minutes\n77881234") === "[]");
ok("0334: a heading carried in is not renewed by a sentence with no words (Greptile, Graphite, CodeRabbit on #393)", c("Security code", "Please contact support.\nCall 5551234") === "[]" && c("Security code", "Hello there. Your number is 482913") === "[]" && c("Security code", "Please wait while we prepare your requested information.\nCall us on 55512345") === "[]");
ok("0334: a barcode is not a code, in Persian or Russian (CodeRabbit on #393)", c("", "بارکد: ۱۲۳۴۵۶۷۸") === "[]" && c("", "Штрихкод: 12345678") === "[]" && c("", "بار\u200cکد: ۱۲۳۴۵۶۷۸") === "[]");
ok("0334: a Persian code word with its endings is still one", c("", "کدتان: ۴۸۲۹۱۳") === '["482913"]' && c("", "Ваш код: 482913") === '["482913"]');
ok("0334: an Arabic code word after its article is one (Greptile on #393)", c("", "الرمز: ٤٨٢٩١٣") === '["482913"]' && c("", "الكود: ٤٨٢٩١٣") === '["482913"]' && c("", "رمز التحقق الخاص بك: ٤٨٢٩١٣") === '["482913"]' && c("", "أدخل الرمز ٤٨٢٩١٣ للدخول") === '["482913"]');
{
    // A long body with many code words and naming words and no number
    // (CodeRabbit on #393 measured 4.5 s at 176 KB before): bounded.
    const big = "code tracking ".repeat(12600);
    const t0 = Date.now();
    const got = N.codes("", big);
    ok("0334: a 176 KB body of code words and naming words is read in under 300 ms (" + (Date.now() - t0) + " ms)", got.length === 0 && Date.now() - t0 < 300);
    // One word of 20,000 code words (Greptile on #393): the look back
    // for a longer word is bounded, so it is read at once too.
    {
        // One naming word, then 20,000 code words: each look for spaces
        // between is a few characters, never back to that word.
        const t2 = Date.now();
        const got2 = N.codes("", "tracking " + "code ".repeat(20000));
        ok("0334: one naming word before 20,000 code words is read in under 300 ms (" + (Date.now() - t2) + " ms)", got2.length === 0 && Date.now() - t2 < 300);
    }
    for (const one of ["код".repeat(20000), "الرمز".repeat(20000)]) {
        const t1 = Date.now();
        const none = N.codes("", one + " 482913");
        ok("0334: one word of 20,000 code words is read in under 300 ms (" + (Date.now() - t1) + " ms)", none.length === 0 && Date.now() - t1 < 300);
    }
}
ok("0334: Unicode is not a code word", c("", "Unicode 15.1 update 104512") === '[]');
ok("0334: a tracking code after another code word is still not a code", c("", "OTP 482913. Tracking code 123456") === '["482913"]');
ok("0334: ... in the same sentence too", c("", "OTP 482913 tracking code 123456") === '["482913"]');
ok("0334: an English bill code is not a code", c("", "Bill code 482913") === '[]');
ok("0334: border is not order", c("", "Your border code is 482913") === '["482913"]');
ok("0334: a Persian national code is not a code", c("", "کد ملی ۰۰۱۲۳۴۵۶") === '[]');
ok("0334: an order number beside a code is not the code", c("Ali", "Order 77881234 shipped, code 482913") === '["482913"]');

// When a card waits.
const st = (o) => Object.assign({ dnd: false, scheduleOn: false, from: "22:00", to: "07:00", now: 12 * 60, fullscreen: false }, o);
ok("0194: a normal card shows", N.quietReason({ urgency: 1 }, st({})) === "");
ok("0194: do not disturb holds a card", N.quietReason({ urgency: 1 }, st({ dnd: true })) === "dnd");
ok("0194: critical shows through do not disturb", N.quietReason({ urgency: 2 }, st({ dnd: true })) === "");
ok("0194: quiet hours hold a card at 23:30", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 23 * 60 + 30 })) === "quiet hours");
ok("0194: quiet hours hold a card at 06:59", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 6 * 60 + 59 })) === "quiet hours");
ok("0194: quiet hours end at 07:00", N.quietReason({ urgency: 1 }, st({ scheduleOn: true, now: 7 * 60 })) === "");
ok("0194: quiet hours off do nothing", N.quietReason({ urgency: 1 }, st({ scheduleOn: false, now: 23 * 60 })) === "");
ok("0194: a window in one day works (13:00 to 14:00)", N.inWindow(13 * 60 + 5, 13 * 60, 14 * 60) && !N.inWindow(14 * 60, 13 * 60, 14 * 60));
ok("0194: from == to is no window", !N.inWindow(600, 600, 600));
ok("0194: a bad time is no window", N.minutesOf("25:00") === -1 && N.minutesOf("7:5") === -1 && N.minutesOf("07:05") === 425);
ok("0194: a full-screen app holds a card", N.quietReason({ urgency: 1 }, st({ fullscreen: true })) === "full screen");
ok("0194: critical shows over a full-screen app", N.quietReason({ urgency: 2 }, st({ fullscreen: true })) === "");

// How long a card stays.
ok("0335: a card stays until it is closed, whatever its sender's time", N.timeoutFor({ urgency: 1, summary: "Hi", body: "", expire: 5000 }) === 0 && N.timeoutFor({ urgency: 1, summary: "Hi", body: "", expire: -1 }) === 0);
ok("0335: critical stays until dismissed", N.timeoutFor({ urgency: 2, transient: true, summary: "", body: "", expire: 3000 }) === 0);
ok("0335: a transient card goes: 5 s when short, longer when long, at most 12 s", N.timeoutFor({ urgency: 1, transient: true, summary: "Hi", body: "", expire: -1 }) === 5000 && N.timeoutFor({ urgency: 1, transient: true, summary: "", body: "x".repeat(500), expire: -1 }) === 12000);
ok("0335: a transient card's sender time is kept between 2 and 30 s", N.timeoutFor({ urgency: 1, transient: true, summary: "", body: "", expire: 500 }) === 2000 && N.timeoutFor({ urgency: 1, transient: true, summary: "", body: "", expire: 90000 }) === 30000);
const R = (k, app) => ({ key: k, app: app });
const dk = N.decks([R(9, "Telegram"), R(8, "Calendar"), R(7, "Telegram"), R(6, "Telegram"), R(5, "Mail")]);
ok("0335: one deck per app, in the order of their newest card", dk.map(d => d.app).join(",") === "Telegram,Calendar,Mail");
ok("0335: an app's cards keep the order they came, newest first", dk[0].keys.join(",") === "9,7,6");
ok("0335: more than two cards stack, two or fewer do not", dk[0].stacked === true && dk[1].stacked === false && N.decks([R(2, "A"), R(1, "A")])[0].stacked === false);
ok("0335: nothing is no deck, and a missing row is skipped", N.decks([]).length === 0 && N.decks(null).length === 0 && N.decks([null, R(1, "A")]).length === 1);
ok("0335: an app named constructor or toString is an app (Greptile on #394)", N.decks([R(3, "constructor"), R(2, "toString"), R(1, "constructor")]).map(d => d.app + ":" + d.keys.join("+")).join(",") === "constructor:3+1,toString:2");
// A list model as QML has it, for syncList.
function FakeModel(items) {
    this.items = items.map(x => Object.assign({}, x));
    this.made = 0;
    Object.defineProperty(this, "count", { get: () => this.items.length });
}
FakeModel.prototype.get = function (i) { return this.items[i]; };
FakeModel.prototype.insert = function (i, x) { this.made++; this.items.splice(i, 0, Object.assign({}, x)); };
FakeModel.prototype.move = function (a, b, n) { const m = this.items.splice(a, n); this.items.splice(b, 0, ...m); };
FakeModel.prototype.remove = function (i, n) { this.items.splice(i, n); };
FakeModel.prototype.setProperty = function (i, k, v) { this.items[i][k] = v; };
{
    const m = new FakeModel([{ app: "A", keys: "1" }, { app: "B", keys: "2" }]);
    const a0 = m.items[0], b0 = m.items[1];
    N.syncList(m, [{ app: "A", keys: "1" }, { app: "B", keys: "2" }], "app");
    ok("0335: the same decks again change nothing (a row updated in place keeps every card; Greptile on #394)", m.items[0] === a0 && m.items[1] === b0 && m.made === 0);
    N.syncList(m, [{ app: "C", keys: "5" }, { app: "B", keys: "2,4" }, { app: "A", keys: "1" }], "app");
    ok("0335: a new deck is made, the others keep theirs, moved and changed in place", m.made === 1 && m.items.map(x => x.app).join("") === "CBA" && m.items[1] === b0 && m.items[1].keys === "2,4" && m.items[2] === a0);
    N.syncList(m, [{ app: "A", keys: "1" }], "app");
    ok("0335: decks that went are removed", m.items.length === 1 && m.items[0] === a0);
}
{
    const rows = [];
    for (let k = 150; k >= 1; k--) rows.push({ key: k });
    const t = N.trimRows(rows, [150, 120, 30, 1], 100);
    ok("0335: past a hundred rows the oldest go, and their cards with them (Greptile on #394)", t.rows.length === 100 && t.cards.join(",") === "150,120" && t.gone.length === 50 && t.gone[0] === 50);
    const u = N.trimRows(rows.slice(0, 10), [10, 3], 100);
    ok("0335: within the limit nothing goes", u.rows.length === 10 && u.cards.join(",") === "10,3" && u.gone.length === 0);
}
ok("0335: Persian or Arabic digits first decide nothing; the first letter does (Graphite, Greptile on #394)", !N.rtl("۴۸۲۹۱۳ is your code") && !N.rtl("۱۲۳ Build complete") && !N.rtl("٤٨٢ ، Done") && N.rtl("۱۲۳ پرداخت شد"));
ok("0335: Arabic marks and punctuation first decide nothing", !N.rtl("\u064B\u060C Hello") && N.rtl("\u060C \u0633\u0644\u0627\u0645"));
// Executable layout cases (Greptile on #395): every open deck fits its room.
{
    const L = o => N.deckLayout(Object.assign({ gap: 8, line: 28, peek: 8, closed: false, reply: -1 }, o));
    const fitsRoom = (r, room) => r.height <= room && r.offsets.every((y, i) => !r.shown[i] || y + r.sizes[i] <= room - (r.overflows ? 36 : 0));
    let r = L({ heights: [100, 100, 100], room: 1000 });
    ok("0336 layout: all fit: every card shown, one after another", r.shown.every(x => x) && r.offsets.join(",") === "0,108,216" && r.height === 316 && !r.overflows);
    r = L({ heights: [100, 100, 100, 100, 100], room: 300 });
    ok("0336 layout: a shrinking room: the newest that fit, then the line; the deck within its room", r.fits === 2 && r.shown.join(",") === "true,true,false,false,false" && r.overflows && r.height === 244 && fitsRoom(r, 300));
    ok("0336 layout: a card not shown lies under the last shown", r.offsets[4] === 108);
    r = L({ heights: [100, 100, 100, 100, 100], room: 300, reply: 4 });
    ok("0336 layout: the card being answered is kept, the cards before it giving way", r.keep === 4 && r.shown.join(",") === "true,false,false,false,true" && r.offsets[4] === 108 && fitsRoom(r, 300));
    r = L({ heights: [100, 100, 400], room: 300, reply: 2 });
    ok("0336 layout: a kept reply taller than the room is cut to what is left, and the deck stays within its room", r.keep === 2 && r.shown.join(",") === "false,false,true" && r.sizes[2] === 264 && r.height === 300 && fitsRoom(r, 300));
    r = L({ heights: [500], room: 300 });
    ok("0336 layout: one card taller than the room is cut to the room, no line", r.shown[0] && !r.overflows && r.sizes[0] === 300 && r.height === 300);
    r = L({ heights: [100, 120, 120], room: 1000, closed: true });
    ok("0336 layout: closed: the front and two edges", r.height === 116 && r.offsets.join(",") === "0,8,16");
    let worst = true;
    for (let room = 40; room <= 900; room += 37)
        for (const reply of [-1, 0, 3, 7])
            if (!fitsRoom(L({ heights: [90, 140, 60, 210, 120, 80, 260, 100], room: room, reply: reply }), room)) worst = false;
    ok("0336 layout: at every room from 40 to 900, with or without a reply, the deck never passes its room", worst);
    ok("0336 drawn: the lead always; others while they fit", N.drawnCount([500, 100, 100], 700, 8) === 2 && N.drawnCount([900, 10], 700, 8) === 1 && N.drawnCount([100, 100, 100], 700, 8) === 3);
    ok("0336 reserve: the line's room only when decks wait or the natural heights do not fit", N.lineReserve([300, 300], 0, 700, 36, 8) === 0 && N.lineReserve([400, 400], 0, 700, 36, 8) === 36 && N.lineReserve([100], 2, 700, 36, 8) === 36);
}
ok("0336: a kana middle dot or voicing mark first decides nothing (CodeRabbit on #394)", N.rtl("\u30FB\u0633\u0644\u0627\u0645") && N.rtl("\u309B\u0633\u0644\u0627\u0645") && !N.rtl("\u30FB\u30AB\u30BF"));
ok("0336: a Syriac vowel mark or superscript alaph first decides nothing", !N.rtl("\u0711Hello") && !N.rtl("\u0730Hello") && N.rtl("\u0710\u0712"));
ok("0335: Hindi and Thai read left to right, Hebrew right to left", !N.rtl("नमस्ते दुनिया") && !N.rtl("สวัสดี") && N.rtl("שלום עולם"));
ok("0335: Persian and Arabic words read right to left", N.rtl("کد تایید شما ۴۸۲۹۱۳") && N.rtl("رمز التحقق") && N.rtl("  ۱۲۳ پرداخت"));
ok("0335: English and other left-to-right words do not", !N.rtl("Your build passed") && !N.rtl("Привет") && !N.rtl("確認コード"));
ok("0335: the first letter decides; numbers and marks do not", N.rtl("123 — سلام Hello") && !N.rtl("123 — Hello سلام") && !N.rtl("123 456") && !N.rtl(""));
ok("0335: markup is not a letter", N.rtl("<b>سلام</b>"));

// The centre.
const r = (k, app, t, extra) => Object.assign({ key: k, app, summary: "s", body: "b", urgency: 1, time: t, read: false }, extra || {});
ok("0194: the same message from two tabs is one", N.sameAs(r(1, "Mail", 1000), r(2, "Mail", 2500)));
ok("0194: the same message later is two", !N.sameAs(r(1, "Mail", 1000), r(2, "Mail", 9000)));
ok("0194: the same words from another app are two", !N.sameAs(r(1, "Mail", 1000), r(2, "Chat", 1000)));
const g = N.groups([r(1, "Chat", 9), r(2, "Mail", 8), r(3, "Chat", 7, { read: true })]);
ok("0194: rows group by app, newest group first", g.length === 2 && g[0].app === "Chat" && g[0].rows.length === 2 && g[1].app === "Mail");
ok("0194: a group counts its unread", g[0].unread === 1 && g[1].unread === 1);
const kept = N.keep([r(1, "A", 9, { transient: true }), r(2, "B", 8, { codes: ["482913"] }), r(3, "C", 7), r(4, "D", 6), r(5, "E", 5)], 2);
ok("0194: transient rows and codes are never kept on disk", kept.length === 2 && kept[0].key === 3 && kept[1].key === 4);
ok("0194: what is kept holds no actions", kept[0].actions === undefined);
const now = new Date(2026, 11, 16, 15, 0, 0).getTime();
ok("0194: just now says now", N.ago(now - 20000, now) === "now");
ok("0194: minutes ago", N.ago(now - 5 * 60000, now) === "5m");
ok("0194: hours ago today", N.ago(now - 2 * 3600000, now) === "2h");
ok("0194: yesterday", N.ago(new Date(2026, 11, 15, 20, 0).getTime(), now) === "Yesterday");
ok("0194: older says the day", N.ago(new Date(2026, 11, 14, 9, 0).getTime(), now) === "Dec 14");
ok("0194: the bar's count stops at 9+", N.countLabel(3) === "3" && N.countLabel(12) === "9+");

// ADR 0225: what matters, critical first, do not disturb until, muted apps, pictures.
const fn = (name) => typeof N[name] === "function";
const has = (name, f) => { try { return fn(name) && f(); } catch (e) { return false; } };
ok("0225: the line under the count is the newest unread one in words", has("headline", () =>
    N.headline([r(1, "Mail", 9, { summary: "New mail", body: "From Sara" }), r(2, "Chat", 8, { summary: "Old" })]) === "New mail, From Sara"));
ok("0225: a critical one is named before a newer one", has("headline", () =>
    N.headline([r(1, "Mail", 9, { summary: "New mail" }), r(2, "Power", 8, { summary: "Battery low", body: "12% left", urgency: 2 })]) === "Battery low, 12% left"));
ok("0225: a read critical one is not named again", has("headline", () =>
    N.headline([r(1, "Mail", 9, { summary: "New mail", body: "" }), r(2, "Power", 8, { summary: "Battery low", urgency: 2, read: true })]) === "New mail"));
ok("0225: a long body is left to the row", has("sayRow", () => N.sayRow({ summary: "Build done", body: "x".repeat(80) }) === "Build done"));
ok("0225: a summary ending in a colon takes the body after a space", has("sayRow", () => N.sayRow({ summary: "Sara:", body: "<b>see you</b>" }) === "Sara: see you"));
ok("0225: nothing unread names nothing", has("headline", () => N.headline([r(1, "Mail", 9, { read: true })]) === ""));
ok("0225: a muted app is named only when nothing else is unread", has("headline", () =>
    N.headline([r(1, "Chat", 9, { summary: "Ping", body: "" }), r(2, "Mail", 8, { summary: "Mail", body: "" })], ["Chat"]) === "Mail" &&
    N.headline([r(1, "Chat", 9, { summary: "Ping", body: "" })], ["Chat"]) === "Ping"));
const gc = N.groups([r(1, "Chat", 9), r(2, "Mail", 8), r(3, "Power", 7, { urgency: 2 }), r(4, "Mail", 6, { urgency: 2 })]);
ok("0225: groups with a critical one come first, in their order", gc.length === 3 && gc[0].app === "Mail" && gc[1].app === "Power" && gc[2].app === "Chat");
ok("0225: a critical one comes first in its group", gc[0].rows[0].key === 4 && gc[0].rows[1].key === 2);
const at17 = new Date(2026, 11, 17, 17, 4, 0).getTime();
ok("0225: 1 hour ends an hour on", has("dndEnd", () => N.dndEnd("hour", at17, { on: false, to: "07:00" }) === at17 + 3600000 && N.dndLabel(true, at17 + 3600000) === "Until 18:04"));
ok("0225: until morning ends at the next 07:00", has("dndEnd", () => N.dndEnd("morning", at17, { on: false, to: "06:00" }) === new Date(2026, 11, 18, 7, 0).getTime()));
ok("0225: until morning before 07:00 ends the same morning", has("dndEnd", () => N.dndEnd("morning", new Date(2026, 11, 17, 5, 30).getTime(), { on: false }) === new Date(2026, 11, 17, 7, 0).getTime()));
ok("0225: until morning follows the quiet hours' end when they are on", has("dndEnd", () => N.dndEnd("morning", at17, { on: true, to: "08:30" }) === new Date(2026, 11, 18, 8, 30).getTime()));
ok("0225: On has no end, Off is off", has("dndEnd", () => N.dndEnd("on", at17, {}) === 0 && N.dndEnd("off", at17, {}) === -1));
ok("0225: the row says Off, On or Until", has("dndLabel", () => N.dndLabel(false, 0) === "Off" && N.dndLabel(true, 0) === "On" && N.dndLabel(true, new Date(2026, 11, 18, 7, 0).getTime()) === "Until 07:00"));
ok("0225: the lit chip follows do not disturb and its end", has("dndChoice", () =>
    N.dndChoice(false, 123, "hour") === "off" && N.dndChoice(true, 0, "") === "on" && N.dndChoice(true, 123, "morning") === "morning" && N.dndChoice(true, 0, "hour") === "on"));
ok("0225: a muted app's card waits in the centre", N.quietReason({ urgency: 1, app: "Chat" }, st({ muted: ["Chat"] })) === "muted");
const mutes = N.quietReason({ urgency: 1, app: "Chat" }, st({ muted: ["Chat"] })) === "muted";
ok("0225: a muted app's critical card still shows", mutes && N.quietReason({ urgency: 2, app: "Chat" }, st({ muted: ["Chat"] })) === "");
ok("0225: another app's card still shows", mutes && N.quietReason({ urgency: 1, app: "Mail" }, st({ muted: ["Chat"] })) === "");
ok("0225: M mutes, and M again unmutes", has("toggleMuted", () =>
    JSON.stringify(N.toggleMuted(["Mail"], "Chat")) === '["Chat","Mail"]' && JSON.stringify(N.toggleMuted(["Chat", "Mail"], "Chat")) === '["Mail"]'));
ok("0225: a picture from Quickshell or a local file is drawn", has("safeImage", () =>
    N.safeImage("image://qsimage/12/3") === "image://qsimage/12/3" && N.safeImage("/tmp/a.png") === "file:///tmp/a.png" && N.safeImage("file:///home/x/a.png") === "file:///home/x/a.png"));
ok("0225: a picture from the network or with a quote is never drawn", has("safeImage", () =>
    N.safeImage("https://evil.example/a.png") === "" && N.safeImage("http://x/a") === "" && N.safeImage('/tmp/a".png') === "" && N.safeImage("file://host/a.png") === "" && N.safeImage("") === ""));
JS
)

tally < <(python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def ok(name, cond): print(("PASS " if cond else "FAIL ") + name)
def read(p):
    try: return open(os.path.join(root, p)).read()
    except OSError: return ""

svc = read("shell/services/Notifications.qml")
ok("0194: the shell has a notification service", "NotificationServer" in svc)
ok("0194: the service imports Notify.js", 'import "Notify.js" as Notify' in svc)
ok("0194: it takes the service from mako, only once mako shows nothing", "makoctl list" in svc and "pkill -x mako" in svc and "if (code === 0) server.active = true;" in svc and "retake.start()" in svc)
ok("0194: it supports actions, links, images and replies", all(p + ": true" in svc for p in ("actionsSupported", "bodyMarkupSupported", "bodyHyperlinksSupported", "imageSupported", "inlineReplySupported", "persistenceSupported")))
ok("0194: its history lives in the state directory", "/simurvan/notifications.json" in svc and "Notify.keep(" in svc)
# ADR 0379 (review UI-25): the folder that keeps message bodies is this
# person's alone (0700), made as the Clipboard's is; no plain mkdir left.
ok("0379: the history's folder is made 0700", 'mkdir -p \\"$1\\" && chmod 700 \\"$1\\"' in svc and 'execDetached(["mkdir", "-p"' not in svc)
# Greptile on #463: the history is written only after the folder is made
# private, by the privatize process's successful exit, never beside it.
i_priv = svc.find("id: privatize")
ok("0379: the folder is made private by a waited process, not detached", i_priv > 0 and 'execDetached(["sh", "-c", "mkdir -p' not in svc)
ok("0379: the history file itself is made 0600", 'chmod 600 \\"$2\\"' in svc)
ok("0379: the history is written only when privatize exits 0", re.search(r"id: privatize[\s\S]*?onExited: code => \{\s*if \(code === 0\) root\.writeHistory\(\);", svc) is not None)
# CodeRabbit on #463: writeHistory() has exactly one caller, privatize's
# guarded exit, and the save timer's body calls neither it nor setText.
save_body = re.search(r"id: save[\s\S]*?onTriggered: \{([\s\S]*?)\n        \}\n    \}", svc)
ok("0379: the save timer starts privatize and writes nothing itself", save_body is not None
   and "privatize.running = true;" in save_body.group(1)
   and "writeHistory" not in save_body.group(1) and "setText" not in save_body.group(1))
ok("0379: writeHistory is called only from privatize's exit 0", len(re.findall(r"writeHistory\(\)", svc)) == 2
   and svc.count("store.setText(") == 1 and svc.find("store.setText(") > svc.find("function writeHistory()"))
ok("0194: do not disturb is read from Status (one switch for the shell and mako)", "Status.dnd" in svc)
auto = read("system/usr/share/simurvan/hypr/autostart.lua")
ok("0194: the desktop no longer starts mako itself (D-Bus starts it when the shell is not there)",
   auto != "" and re.search(r'exec_cmd\([^)]*"mako"\)', auto) is None)
shell = read("shell/shell.qml")
# ADR 0333: on every screen, once the bar has drawn (shellRoot.rest).
ok("0194: the cards are made on every screen", re.search(r'Variants \{\s*model: shellRoot\.drawNothing \|\| !shellRoot\.rest \? \[\] : Quickshell\.screens\s*Toasts \{\}', shell) is not None)
ok("0194: the shell answers `notifications`", "function notifications(): void" in shell)
ui = read("shell/services/Ui.qml")
ok("0194: the centre is a panel", '"notifications"' in re.search(r'readonly property var pages: \[([^\]]*)\]', ui).group(1) if ui else False)
ok("0194: the centre has its page", os.path.isfile(os.path.join(root, "shell/panels/notifications/NotificationsPage.qml")))
sc = read("shell/services/Shortcuts.qml")
# Since ADR 0196 the key, the chip and the menu entry are one action.
import json as _json
_acts = {a["id"]: a for a in _json.loads(read("system/usr/share/simurvan/actions.json"))["actions"]}
_n = _acts.get("panel:notifications", {})
ok("0194: SUPER+CTRL+I opens the centre (shown)", _n.get("key") == ["SUPER", "CTRL", "I"])
ok("0194: SUPER+CTRL+I opens the centre (bound)", _n.get("bind") == "CTRL + I" and _n.get("do") == "shell:toggle notifications")
bar = read("shell/bar/Bar.qml")
ok("0194: the bar's bell opens the centre, with I in bar mode", re.search(r'letter: "I"\s*\n\s*page: "notifications"', bar) is not None)
ok("0194: the bar's bell shows only while something is unread (or unfolded)", "Notifications.unread > 0" in bar)
menu = read("shell/services/Menu.qml")
ok("0194: the menu reaches the centre", _n.get("group") == "setup")
doc = read("docs/KEYBINDINGS.md")
ok("0194: the keys document lists SUPER+CTRL+I", "SUPER+CTRL+I" in doc)
toasts = read("shell/bar/Toasts.qml")
ok("0194: cards draw the body as StyledText (no images, no HTML beyond Notify.js)", "Text.StyledText" in toasts and "Notify.bodyHtml" in svc)
ok("0194: a card's link goes through the safe check", "Notify.safeUrl(" in toasts)
ok("0194: no corner is rounded in the cards or the centre", not re.search(r'radius:\s*[1-9]', toasts + read("shell/panels/notifications/NotificationsPage.qml")))
ok("0335: no line counts a card down, and only a transient card goes by itself", "NumberAnimation on remaining" not in toasts and "card.remaining" not in toasts and "running: card.life > 0 && !card.pointed && !reply.input.activeFocus" in toasts and "onTriggered: Notifications.expireCard(card.key)" in toasts)
ok("0335: right click closes a card", "if (m.button === Qt.RightButton) Notifications.dismiss(card.key);" in toasts)
ok("0335: the close button shows only while the pointer is on the card, keeping its place", "opacity: card.pointed ? 1 : 0" in toasts and "enabled: card.pointed" in toasts)
# changed (ADR 0367): under the pointer the card takes the soft glass, never
# an accent line (the menu's rule, Saman).
ok("0335/0367: the edge is the windows' border (red when critical); the pointer lights the card with the soft glass", "border.color: critical ? Theme.danger : Theme.border" in toasts and "border.width: Theme.windowBorder" in toasts and "color: Appearance.glassy(card.pointed ? Qt.tint(Theme.surface, Theme.glassHover) : Theme.surface)" in toasts)
ok("0335: words that read right to left are written from the right in the Persian type", toasts.count("horizontalAlignment: rtl ? Text.AlignRight : Text.AlignLeft") == 2 and toasts.count("font.family: rtl ? Theme.fontFa : Theme.font") == 2)
ok("0335: an app's cards are a deck; three decks show, the line counts the cards of the rest; decks and cards live in list models kept in step", "Notify.decks(Notifications.cards.map(" in toasts and "const shown = all.slice(0, 3);" in toasts and "win.waiting = all.slice(3).reduce((n, d) => n + d.keys.length, 0);" in toasts and 'Notify.syncList(deckModel, order.map(d => ({ app: d.app, keys: d.keys.join(",") })), "app");' in toasts and 'Notify.syncList(cardModel, deck.keyList.map(k => ({ card: k })), "card");' in toasts and "component Deck: Item {" in toasts)
ok("0335: a deck of more than two opens under the pointer and shuts a moment after it leaves", "readonly property bool stacked: n > 2" in toasts and "deck.tryOpen();" in toasts and "if (!deck.stacked || deck.open)" in toasts and "shut.restart();" in toasts and "interval: 350" in toasts and 'onTriggered: if (deck.open && !deck.replying) win.openApp = ""' in toasts)
ok("0335: a closed deck: the newest in front, two edges behind it, the rest not drawn, the count on the front", "tucked: deck.closed && index > 0" in toasts and "hiddenUnder: (deck.closed && index > 2) || !deck.isShown(index)" in toasts and "more: index === 0 && deck.closed ? deck.n - 1 : 0" in toasts and 'text: card.more + " more"' in toasts)
ok("0335: cards slide between closed and open (y, width and the deck's height animate)", toasts.count("NumberAnimation { duration: Theme.motion * 2; easing.type: Easing.OutCubic }") >= 3)
ok("0335: a tucked card takes no click, and the card pointed at is read in the window's coordinates against where it is now", "enabled: !tucked && !hiddenUnder" in toasts and "deck.inside(over.point.scenePosition, x, y, width, height)" in toasts)
ok("0335: the window keeps the corner's whole height, so its own corner never moves under a still pointer; only the cards take the pointer", "implicitHeight: Math.max(1, modelData.height - barHeight - 24)" in toasts and "mask: Region { item: stack }" in toasts)
ok("0335: with the bar on top the decks hang from the top and open downward, newest nearest the bar", "y: Ui.barOnTop ? offset : deck.height - offset - height" in toasts and "y: Ui.barOnTop ? 0 : parent.height - height" in toasts and "const order = Ui.barOnTop ? shown : shown.slice().reverse();" in toasts)
ok("0335: an open deck takes only its room; the rest of its cards are a line to the centre (Greptile on #394)", "room: stack.deckRoom" in toasts and '" more from " + deck.app + " in Notifications"' in toasts and "enabled: !tucked && !hiddenUnder" in toasts)
ok("0335: a row that leaves the history takes its card with it, and its sender is told it expired (Greptile on #394)", "const t = Notify.trimRows([row].concat(root.rows), cards, root.max);" in svc and "if (o) o.expire();" in svc and "root.cards = t.cards;" in svc)
ok("0335: a reply being typed holds its deck open; when it is done the deck shuts if the pointer left (Greptile on #394)", "readonly property bool replying: reply.input.activeFocus" in toasts and "if (it && it.replying)" in toasts and "win.heldBy = deck.app;" in toasts and "if (deck.open && !over.hovered)" in toasts)
ok("0335: one drawer at a time; a reply being typed keeps the others shut until it is done (Greptile on #394, #395)", "readonly property bool open: win.openApp === deck.app" in toasts and "win.openApp = deck.app;" in toasts and 'if (win.heldBy !== "" && win.heldBy !== deck.app)' in toasts and 'if (win.heldBy === "" && over.hovered)' in toasts and 'if (win.openApp !== "" && win.openApp !== deck.app)' in toasts)
ok("0335: a deck that leaves takes its open drawer and its hold with it", 'if (win.openApp !== "" && !shown.some(d => d.app === win.openApp))' in toasts and 'if (win.heldBy !== "" && !shown.some(d => d.app === win.heldBy))' in toasts)
ok("0335: a card under another is out of reach as a whole, keys included", "        enabled: !tucked && !hiddenUnder" in toasts)
ok("0335: a deck that becomes stacked under the pointer opens at once (Greptile on #394)", "} else if (over.hovered) {" in toasts and "onStackedChanged: {" in toasts)
ok("0336: the lead (the deck answered, else the open one, else the nearest) goes first, the others from the bar outward; the rest are hidden, kept, and counted in the line", "const list = Ui.barOnTop ? items : items.reverse();" in toasts and 'd.app === (win.heldBy !== "" ? win.heldBy : win.openApp)' in toasts and "Notify.drawnCount(list.map((d, i) => i === 0 ? d.implicitHeight : d.restHeight), stack.deckRoom, stack.spacing)" in toasts and "spare: stack.fitted[app] !== true" in toasts and "visible: !spare" in toasts and "readonly property int moreCount: win.waiting + spareCards" in toasts)
ok("0336: the line's room is kept from natural heights, never from what is drawn, and no app name is special (Greptile on #395)", "Notify.lineReserve(stack.order.map(d => d.naturalHeight), win.waiting, win.height" in toasts and "readonly property real deckRoom: win.height - stack.reserve" in toasts and "const set = Object.create(null);" in toasts and "const set = {}" not in toasts)
ok("0336: a deck lies as Notify.deckLayout says: offsets, sizes (a card cut short clips) and height", "return Notify.deckLayout({" in toasts and "implicitHeight: deck.layout.height" in toasts and "height: tucked ? deck.frontHeight : (deck.layout.sizes[index] ?? implicitHeight)" in toasts and "clip: true" in toasts and "readonly property real offset: deck.layout.offsets[index] ?? 0" in toasts)
ok("0336: the card being answered is passed to the layout", "reply: deck.replyIndex" in toasts)
ok("0336: ADR 0335 says three decks, and the history's limit", "Three decks show at most (point 5)" in open(root + "/docs/adr/0335-a-notification-stays-until-you-close-it.md").read() and "a card whose row leaves it\n   expires with it" in open(root + "/docs/adr/0335-a-notification-stays-until-you-close-it.md").read())
ok("0336: the record is written and indexed, and the CHANGELOG says it", os.path.exists(root + "/docs/adr/0336-the-notification-corner-never-leaves-the-screen.md") and "[0336](0336-the-notification-corner-never-leaves-the-screen.md)" in open(root + "/docs/adr/README.md").read() and "ADR 0336" in open(root + "/CHANGELOG.md").read())
ok("0335: the record is written and indexed, and the CHANGELOG says it", any(n.startswith("0335-") for n in os.listdir(os.path.join(root, "docs/adr"))) and "0335-" in read("docs/adr/README.md") and "ADR 0335" in read("CHANGELOG.md"))
page = read("shell/panels/notifications/NotificationsPage.qml")
ok("0207: the answer first: how many are new, large, and from how many apps", '" new"' in page and "22 * Appearance.textScale" in page and '" from " + root.appCount' in page)
ok("0207: the summary says why cards wait (do not disturb, quiet hours, full screen)", '"dnd": "Do not disturb is on' in page and '"quiet hours":' in page and '"full screen":' in page)
ok("0207: an empty centre says what lands here", '"Cards from apps land here when they leave the corner"' in page)
# ADR 0225: do not disturb became a row of chips; quiet hours stays a ToggleRow.
ok("0207: do not disturb and quiet hours are plain rows that Enter and Left/Right turn", page.count("ToggleRow {") >= 1 and "component ToggleRow: PanelRow" in page and ("DndRow {" in page or page.count("ToggleRow {") >= 2))
ok("0207: the hours show only while quiet hours are on", page.count("visible: Notifications.scheduleOn") >= 2)
ok("0207: notifications are quiet rows with no box (a Feel fill, no border)", "component NoteRow: FocusScope" in page and "Feel {" in page and "border." not in page)
ok("0207: no accent edge or ring on a chosen notification", "border.color: item.activeFocus ? Theme.accent" not in page)
ok("0207: Delete closes one, Shift+Delete the app's, 1 to 3 its actions", "root.close(note, note.modelData.key)" in page and "root.closeApp(note, note.modelData.app)" in page and "note.offer(k - Qt.Key_1)" in page)
ok("0207: actions and codes to copy are words, not buttons", "readonly property var offers:" in page and '"Copy " + c' in page and re.search(r'(?<![A-Za-z])Button \{', page) is None)
ok("0207: C twice within 3 s clears all, the rows go red, Esc keeps them", "root.clearArmed = true" in page and "interval: 3000" in page and "armed: root.clearArmed" in page and '"Press C again to clear all"' in page)
ok("0207: what just happened is said on the summary", 'summary.say("Closed")' in page and 'summary.say("Cleared " + n)' in page)
ok("0207: the keyboard never falls off the panel when a row goes", "function refind()" in page and "Qt.callLater(" in page and "root.refind();" in page)
# changed (ADR 0367): no key-hint footer (Saman); Delete still closes the row.
ok("0207/0367: no keys at the foot; Delete still closes the chosen row", "KeyHints" not in page and "hints: root.hints" not in page and "Qt.Key_Delete" in page)
ok("0207: nothing moves sideways from a notification", re.search(r"Keys\.onLeftPressed: event => \{\s*Ui\.key\(event\);\s*event\.accepted = true;", page) is not None)
ok("0225: the line under the count names what matters, after why cards wait", "Notify.headlineRow(Notifications.rows, Notifications.muted)" in page and 'root.headline !== "" ? root.headline' in page and page.find('"full screen": "An app fills') < page.find('root.headline !== "" ? root.headline'))
ok("0225: a critical headline is said in red", "root.headRow.urgency === 2 ? Theme.danger" in page)
ok("0225: do not disturb is one row of chips: Off, 1 hour, Until morning, On", "component DndRow: FocusScope" in page and all('text: "%s"' % t in page for t in ("Off", "1 hour", "Until morning", "On")) and "Notifications.setDndFor(c.id)" in page)
ok("0225: the row says when it ends", "Notify.dndLabel(Status.dnd === true, Notifications.dndUntil)" in page)
ok("0225: Left and Right move between the chips, Enter picks", re.search(r"component DndRow.*?Qt\.Key_Left.*?dnd\.at - 1.*?Qt\.Key_Right.*?dnd\.at \+ 1.*?Qt\.Key_Return.*?dnd\.pick\(dnd\.at\)", page, re.S) is not None)
ok("0225: the chips are fills, no edge", re.search(r"component DndRow.*?component ToggleRow", page, re.S) is not None and "border." not in page)
ok("0225: the end lives in the service, kept with the history, one Timer, no polling", "property double dndUntil" in svc and "dnd: { until: root.dndUntil, choice: root.dndChoice }" in svc and "Timer { id: dndTimer; repeat: false;" in svc and "Status.setDnd(false)" in svc)
ok("0225: do not disturb turned off elsewhere forgets a pending end", "function onDndChanged()" in svc and "Status.dnd === false" in svc and "root.clearDndEnd()" in svc)
ok("0225: an end that passed while asleep ends when the centre opens or a card comes", "Notifications.checkDndEnd()" in page and "root.checkDndEnd();" in svc)
ok("0225: each app's header has its icon at 22 px and its count", re.search(r"AppMark \{\s*row: group\.modelData\.rows\[0\]\s*size: 22\s*usePicture: false\s*lineIcon: \"app-window\"", page) is not None and "text: group.modelData.rows.length" in page)
mark = read("shell/components/AppMark.qml")
ok("0225: an app with no icon gets a line icon, stroke 2", "property string lineIcon" in mark and "weight: 2" in mark and "root.usePicture" in mark)
ok("0225: a notification's picture shows small at its right, rounded, never fetched", "ClippingRectangle {" in page and "width: 48" in page and "Notify.safeImage(modelData.image" in page and "Notify.safeImage(n.image" in svc)
ok("0225: M mutes the chosen notification's app; the header has a control and says Muted", "k === Qt.Key_M" in page and "root.toggleMute(note.modelData.app)" in page and "root.toggleMute(group.modelData.app)" in page and 'text: "Muted"' in page)
ok("0225: muting is said on the summary", '(on ? "Muted " : "Unmuted ")' in page)
# changed (ADR 0367): no footer names it; M still mutes the chosen row's app.
ok("0225/0367: M mutes the chosen row's app, no footer names it", "Qt.Key_M" in page and '["M", Notifications.isMuted' not in page)
ok("0225: muted apps are kept with the history and hold their cards", "muted: root.muted," in svc and "o.muted" in svc and "muted: root.muted" in svc)
PY
)

echo "shell notifications: $PASS passed, $FAIL failed"
((FAIL == 0))
