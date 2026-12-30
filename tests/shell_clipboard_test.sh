#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# The clipboard's history (ADR 0329): the history's logic
# (shell/services/ClipboardLogic.js) run with node, and the service, the
# menu's Clipboard tab and SUPER+V checked to use it as the record says.
# `simurvan clip capture` and `sweep` are tested by cargo (clip.rs).
# Needs node; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
js() {
    JS_CHECKS=$2 node - "$1" <<'EOF'
const fs = require("fs"), vm = require("vm");
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read " + process.argv[2]); process.exit(0); }
const ctx = { console, Date };
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\nthis.LIMIT = LIMIT; this.PINS = PINS; this.SECRET_MS = SECRET_MS;", ctx); }
catch (e) { console.log("FAIL cannot load " + process.argv[2] + ": " + e); process.exit(0); }
ctx.ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
try { vm.runInContext(process.env.JS_CHECKS, ctx); }
catch (e) { console.log("FAIL " + e); }
EOF
}
tally() {
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf '%s\n' "$line" ;;
        esac
    done
}

L=$ROOT/shell/services/ClipboardLogic.js
S=$ROOT/shell/services/Clipboard.qml
V=$ROOT/shell/launcher/clipboard/ClipboardView.qml
LA=$ROOT/shell/launcher/Launcher.qml

tally < <(TZ=Asia/Tehran js "$L" '
const T0 = Date.UTC(2026, 11, 26, 8, 0, 0);   // 11:30 in Tehran
const text = (t, kind, at) => fromCapture({ type: "text", kind: kind || "text", text: t }, at === undefined ? T0 : at, "Foot", 0);
let n = 1;
const mk = (t, kind, at) => Object.assign(text(t, kind, at), { id: n++ });

// A copy becomes an entry; what is not one is nothing.
const e = fromCapture({ type: "text", kind: "link", text: "https://github.com/x" }, T0, "Chromium", 7);
ok("an entry from a capture line: its kind, words, app and time", e.kind === "link" && e.text === "https://github.com/x" && e.from === "Chromium" && e.at === T0 && e.id === 7 && e.pinned === false);
const img = fromCapture({ type: "image", path: "/s/a.png", mime: "image/png", width: 1920, height: 1080, bytes: 421888 }, T0, "", 8);
ok("a picture: its file, kind and size", img.kind === "image" && img.path === "/s/a.png" && img.width === 1920 && img.bytes === 421888);
ok("not entries: sensitive, clear, skip, empty words, a picture with no file", [{ type: "sensitive" }, { type: "clear" }, { type: "skip", why: "large" }, { type: "text", text: "  " }, { type: "image" }, null].every(x => fromCapture(x, T0, "", 1) === null));

// ADR 0334: a one-time code a notification just copied is kept as a secret.
const otp = fromCapture({ type: "text", kind: "text", text: "482913" }, T0, "", 9);
const P = (t, at) => [{ text: t, at: at }];
ok("a code the shell just copied comes back as a secret", asCode(otp, P("482913", T0 - 300), T0).kind === "secret");
ok("its words are kept as they are", asCode(otp, P("482913", T0 - 300), T0).text === "482913");
ok("other words copied then are what they are", asCode(otp, P("111111", T0 - 300), T0).kind === "text");
ok("the same words copied later by hand are what they are", asCode(otp, P("482913", T0 - 6000), T0).kind === "text");
ok("nothing expected, nothing changes; a picture is never a code", asCode(otp, [], T0) === otp && asCode(otp, null, T0) === otp && asCode(img, P("482913", T0), T0) === img);
// Two copies before the first comes back (Greptile on #393): both stay secrets.
const two = [{ text: "482913", at: T0 - 400 }, { text: "731940", at: T0 - 200 }];
const otp2 = fromCapture({ type: "text", kind: "text", text: "731940" }, T0, "", 10);
ok("two codes copied one after the other both come back as secrets", asCode(otp, two, T0).kind === "secret" && asCode(otp2, pendingAfter(two, otp, T0), T0).kind === "secret");
ok("the one that came back leaves the list, the other waits", pendingAfter(two, otp, T0).map(p => p.text).join(",") === "731940");
ok("copies older than 5 s leave the list", pendingAfter([{ text: "1", at: T0 - 6000 }, { text: "2", at: T0 - 10 }], null, T0).length === 1);
// A secret copied again from the history stays a secret (Greptile on #393).
const kept1 = add([], asCode(otp, P("482913", T0 - 300), T0)).list;
const reCopy = fromCapture({ type: "text", kind: "text", text: "482913" }, T0 + 20000, "", 11);
const kept2 = add(kept1, reCopy).list;
ok("a code copied again from the history stays a secret, and is never written down", kept2.length === 1 && kept2[0].kind === "secret" && toFile(kept2, false).indexOf("482913") < 0);
const late = fromCapture({ type: "text", kind: "text", text: "482913" }, T0 + 61000, "", 12);
ok("the same words copied by hand after the secret minute are what they are (CodeRabbit on #393)", add(kept1, late).list[0].kind === "text");

// New on top; the same again moves up, keeping its pin and first app.
let list = [];
list = add(list, mk("one")).list;
list = add(list, mk("two")).list;
ok("newest first", list.map(x => x.text).join() === "two,one");
list = togglePin(list, list[1].id, T0);
const again = Object.assign(mk("one"), { from: "Telegram" });
list = add(list, again).list;
ok("copied again: moves up, once, keeps its pin, its id and the app it first came from", list.length === 2 && list[0].text === "one" && list[0].pinned && list[0].id === 1 && list[0].from === "Foot");

// The limit takes the oldest unpinned; pins are never taken.
let many = [];
const pinned = mk("keep me");
many = add(many, pinned).list;
many = togglePin(many, pinned.id, T0);
let dropped = [];
for (let i = 0; i < LIMIT + 5; i++) {
    const r = add(many, mk("n" + i));
    many = r.list;
    dropped = dropped.concat(r.dropped);
}
ok("two hundred kept, pins aside; the oldest go and are named", LIMIT === 200 && many.filter(x => !x.pinned).length === 200 && many.some(x => x.text === "keep me") && dropped.length === 5 && dropped[0].text === "n0" && !many.some(x => x.text === "n4") && many.some(x => x.text === "n5"));

// Pins: nine, in the order pinned; a key is never pinned.
let p = [];
for (let i = 0; i < 10; i++) p = add(p, mk("p" + i)).list;
for (let i = 0; i < 9; i++) p = togglePin(p, p[i].id, T0 + i);
ok("nine pins, in the order they were pinned", PINS === 9 && pins(p).length === 9 && pins(p)[0].text === "p9" && pins(p)[8].text === "p1");
ok("a tenth pin is refused", togglePin(p, p[9].id, T0) === null);
ok("unpinning gives the place back", pins(togglePin(p, p[0].id, T0)).length === 8);
const sk = mk("ghp_x", "secret");
ok("a key is never pinned", togglePin(add([], sk).list, sk.id, T0) === null);

// Forget one; forget all but the pins.
ok("forget one", remove(list, list[0].id).length === 1);
ok("CodeRabbit on #388: trim keeps the limit after an unpin and names what left", (() => { let t = []; for (let i = 0; i < 4; i++) t = add(t, mk("t" + i), 3).list; const r = trim(t, 3); return t.length === 3 && r.list.length === 3; })() && (() => { const a = Object.assign(mk("a"), { pinned: true }), b = mk("b"), c = mk("c"); const r = trim([b, c, Object.assign({}, a, { pinned: false })], 2); return r.list.length === 2 && r.dropped.length === 1 && r.dropped[0].text === "a"; })());
ok("CodeRabbit on #388: files copied as a list keep the list type, also when the same words come again", (() => { const f = fromCapture({ type: "text", kind: "file", mime: "text/uri-list", text: "file:///a\nfile:///b\n" }, T0, "", 50); const w = fromCapture({ type: "text", kind: "file", text: "file:///a\nfile:///b\n" }, T0 + 1, "", 51); const l = add(add([], f).list, w).list; return f.mime === "text/uri-list" && w.mime === undefined && l.length === 1 && l[0].mime === "text/uri-list"; })());
ok("CodeRabbit on #388: a file past the limit is read back within it", fromFile(JSON.stringify({ entries: Array.from({ length: LIMIT + 7 }, (_, i) => ({ type: "text", text: "e" + i, at: i })) })).list.length === LIMIT);
ok("forget all keeps the pins", clear(list).length === 1 && clear(list)[0].pinned);

// The file: never a key; read back newest first, broken lines dropped.
const withKey = add(list, mk("ghp_abc", "secret")).list;
const f = toFile(withKey, true);
ok("the file never holds a key", f.indexOf("ghp_abc") < 0 && JSON.parse(f).entries.length === 2 && JSON.parse(f).paused === true);
const back = fromFile(JSON.stringify({ entries: [{ type: "text", text: "old", at: 1 }, { type: "text", text: "new", at: 5 }, { type: "text", kind: "secret", text: "k", at: 9 }, { type: "text", text: "" }, { type: "image" }, "x", { type: "text", text: "new", at: 4 }] }));
ok("read back: newest first, once each, nothing broken, no key", back.list.map(x => x.text).join() === "new,old" && back.paused === false);
ok("a file that does not read: an empty history", fromFile("{ broken").list.length === 0 && fromFile("").list.length === 0);

// A key forgets itself after a minute and says how long it has.
const k = mk("ghp_live", "secret", T0);
ok("a key counts down", forgetIn(k, T0) === "1:00" && forgetIn(k, T0 + 18000) === "0:42" && forgetIn(k, T0 + 99000) === "0:00");
ok("a key is gone after a minute, the rest stays", expire([k, mk("x")], T0 + 59000).length === 2 && expire([k, mk("x")], T0 + 60000).length === 1);

// What a row says.
ok("a link: its place then its path", label(mk("https://www.github.com/simurlabs/os?x=1", "link")) === "github.com/simurlabs/os?x=1" && linkParts("www.example.org").host === "example.org" && linkParts("http://a.io").rest === "");
ok("files: the first name, and how many more", label(mk("file:///home/s/a%20b.md\nfile:///home/s/c.md", "file")) === "a b.md" && detail(mk("file:///a\nfile:///b\nfile:///c", "file")) === "and 2 more");
ok("a picture: Image and its size", label(img) === "Image" && detail(img) === "1920 \u00d7 1080");
ok("words on one line, lines counted", label(mk("a\n  b\tc")) === "a b c" && detail(mk("a\nb\nc")) === "3 lines" && detail(mk("one")) === "");
ok("a key is never in the row", label(mk("ghp_secretvalue", "secret")) === "Key" && detail(mk("ghp_secretvalue", "secret")) === "");

// A colour three ways.
const c1 = color("#3FB6A8"), c2 = color("#fff"), c3 = color("rgb(63, 182, 168)"), c4 = color("hsl(173, 49%, 48%)");
ok("a colour three ways", c1.hex === "#3FB6A8" && c1.rgb === "63, 182, 168" && c1.hsl === "173\u00b0, 49%, 48%");
ok("short hex, rgb() and hsl() read as the same colours", c2.hex === "#FFFFFF" && c3.hex === "#3FB6A8" && Math.abs(parseInt(c4.hex.slice(1, 3), 16) - 63) <= 2);
ok("not a colour", color("#12") === null && color("blue") === null);
ok("Greptile on #388: rgb() in percentages and a hue below zero read too", color("rgb(100%, 0%, 0%)").hex === "#FF0000" && color("rgb(50%, 100%, 0%)").hex === "#80FF00" && color("hsl(-60, 100%, 50%)").hex === "#FF00FF" && color("hsl(420deg, 100%, 50%)").hex === "#FFFF00");

// Search: every word, in the words, the app or the kind.
const s = [mk("git merge --no-ff", "code"), Object.assign(mk("https://github.com", "link"), { from: "Chromium" }), img, mk("ghp_hunter", "secret")];
ok("search: every word must be found", search(s, "git merge").length === 1 && search(s, "git rebase").length === 0);
ok("search: by the app, and by a kind", search(s, "chromium").length === 1 && search(s, "image").length === 1 && search(s, "link").length === 1 && search(s, "key").length === 1);
ok("search: a key is found by its kind, never by its words", search(s, "hunter").length === 0);
ok("search: no words is everything", search(s, "  ").length === 4);

// Sections and ages, in local time.
const min = 60000, hour = 60 * min, day = 24 * hour;
ok("ages: now, minutes, a time today and yesterday, then a date", age(T0, T0) === "now" && age(T0 - 4 * min, T0) === "4 min" && age(T0 - 3 * hour, T0) === "08:30" && age(T0 - day, T0) === "11:30" && age(T0 - 3 * day, T0) === "23 Dec");
const r = rows([mk("a", "text", T0 - min), mk("b", "text", T0 - 2 * hour), mk("c", "text", T0 - day), mk("d", "text", T0 - 5 * day)], T0);
ok("sections: Just now, Today, Yesterday, Earlier, each once", r.filter(x => x.head).map(x => x.head).join() === "Just now,Today,Yesterday,Earlier" && r.length === 8);
ok("how many are kept, said plainly", kept(0, false) === "Nothing kept yet" && kept(1, false) === "1 kept on this computer" && kept(142, false) === "142 kept on this computer" && kept(3, true) === "Paused: nothing new is kept");
ok("a picture kind as people say it", pictureKind("image/png") === "PNG" && pictureKind("image/webp") === "WebP" && pictureKind("image/x-icon") === "Picture");
ok("sizes", size(900) === "900 B" && size(421888) === "412 KB" && size(3 * 1024 * 1024) === "3.0 MB");
')

# ---- The service.
check "the three watchers: words, pictures, and files copied as a list, each through simurvan clip capture" bash -c 'grep -qF "[\"wl-paste\", \"--type\", \"text\", \"--watch\", \"simurvan\", \"clip\", \"capture\", \"text\"]" "$1" && grep -qF "[\"wl-paste\", \"--type\", \"image\", \"--watch\", \"simurvan\", \"clip\", \"capture\", \"image\"]" "$1" && grep -qF "[\"wl-paste\", \"--type\", \"text/uri-list\", \"--watch\", \"simurvan\", \"clip\", \"capture\", \"files\"]" "$1"' _ "$S"
check "paused or not yet read: nothing is kept" grep -qF 'if (root.paused || !root.loaded)' "$S"
check "the file is written whole (atomic) by the history's own writer, never with a key" bash -c 'grep -qF "atomicWrites: true" "$1" && grep -qF "store.setText(Logic.toFile(root.entries, root.paused)" "$1"' _ "$S"
check "the history's folder is its owner's only" grep -qF 'mkdir -p \"$1\" && chmod 700 \"$1\"' "$S"
check "words go back on the clipboard through standard input, never an argument" bash -c 'grep -A1 -F "command: [\"wl-copy\", \"--type\", \"text/plain;charset=utf-8\"]," "$1" | grep -qE "^\s*data: e\.text$" && grep -qF "writer.write(writer.data);" "$1" && ! grep -qE "\"wl-copy\", \"--\", e\\.text" "$1"' _ "$S"
check "CodeRabbit on #388: files go back as a text/uri-list only when they were copied as one (CRLF, as the list is written)" bash -c 'grep -qF "else if (e.mime === \"text/uri-list\")" "$1" && grep -A1 -F "command: [\"wl-copy\", \"--type\", \"text/uri-list\"]," "$1" | grep -qF "data: e.text.replace(/\\r?\\n/g, \"\\r\\n\")" && ! grep -qF "e.kind === \"file\" ? \"text/uri-list\"" "$1"' _ "$S"
check "Greptile on #388: the text written is not kept in the writer afterwards" bash -c 'grep -A3 -F "writer.write(writer.data);" "$1" | grep -qF "writer.data = null;"' _ "$S"
check "Greptile on #388: paused, the watchers stop (no picture written) and are not started again" bash -c 'grep -qF "textWatch.running = !root.paused;" "$1" && grep -qF "imageWatch.running = !root.paused;" "$1" && [[ $(grep -cF "onExited: if (!root.paused)" "$1") == 3 ]] && ! grep -qE "^\s*(text|image)Watch\.running = true;" "$1"' _ "$S"
check "Greptile on #388: paste presses the keys only after its own entry is on the clipboard; one wl-copy at a time, the newest waiting" bash -c 'grep -qF "root.pasteSeq = root.put(e);" "$1" && grep -qF "if (root.pasteSeq === seq) {" "$1" && grep -qF "onExited: code => root.written(writer.seq, code)" "$1" && grep -qF "if (writer.running)" "$1" && grep -qF "root.waiting = req;" "$1" && [[ $(grep -cF "presser.restart()" "$1") == 1 ]] && ! grep -qF "pasteAfter" "$1"' _ "$S"
check "CodeRabbit on #388: an unpin past the limit trims the oldest" bash -c 'sed -n "/function togglePin(id)/,/^    }/p" "$1" | grep -qF "const r = Logic.trim(next);"' _ "$S"
check "the list is made again once a minute at most, never each second of a countdown" bash -c 'grep -qF "readonly property real minute: Math.floor(root.now / 60000) * 60000" "$1" && grep -qF "Logic.rows(Logic.search(root.entries, query), root.minute)" "$1"' _ "$S"
check "Greptile on #388: a picture forgotten in its first minute is swept once more after it" bash -c 'grep -qF "lateSweep.restart();" "$1" && grep -A2 -F "id: lateSweep" "$1" | grep -qF "interval: 61000"' _ "$S"
check "paste: Ctrl+Shift+V in a terminal, Ctrl+V elsewhere, after the menu lets go" bash -c 'grep -qF "\"CTRL SHIFT\" : \"CTRL\"" "$1" && grep -qF "hl.dsp.send_shortcut({ mods = " "$1" && grep -qF "Ui.launcherOpen = false;" "$1" && grep -qF "\"foot\"" "$1"' _ "$S"
check "pictures the history no longer names are swept once the file is saved" bash -c 'grep -qF "command: [\"simurvan\", \"clip\", \"sweep\", root.file]" "$1" && grep -qF "onSaved: if (root.sweepAfter)" "$1"' _ "$S"
check "the watchers start again, backing off" bash -c 'grep -qF "root.wait = Math.min(root.wait * 2, 300000);" "$1" && grep -qF "onExited: if (!root.paused)" "$1"' _ "$S"
check "the shell keeps copies from its start" grep -qF 'Clipboard.ready;' "$ROOT/shell/shell.qml"

# ---- The tab, its page and its keys.
# ADR 0342: Clipboard is a picker, alone, and no longer a tab of the strip.
check "Clipboard is a picker, its page of the card, and no tab of the strip (ADR 0342)" bash -c '! grep -qF "{ id: \"clipboard\", title: \"Clipboard\"" "$1" && grep -qF "var pickers = [\"clipboard\", \"emoji\", \"symbols\"];" "$1" && grep -qF "sourceComponent: ClipboardView {" "$2"' _ "$ROOT/shell/services/MenuText.js" "$LA"
check "the page's keys: Enter pastes, Shift+Enter copies, Alt+Enter opens, Ctrl+P pins, Delete forgets, Alt+1-9 pastes a pin" bash -c 'grep -qF "Clipboard.paste(root.cur);" "$1" && grep -qF "Clipboard.copy(root.cur);" "$1" && grep -qF "Clipboard.open(root.cur);" "$1" && grep -qF "Clipboard.togglePin(root.cur.id);" "$1" && grep -qF "root.pastePin(event.key - Qt.Key_0);" "$1" && grep -qF "root.forgetAll();" "$1"' _ "$V"
check "Greptile on #388: a key that reaches the page (a button had the keys) works, typing goes back to the search" bash -c 'grep -qF "    Keys.onPressed: event => {" "$1" && grep -qF "field.input.insert(field.input.cursorPosition, event.text);" "$1" && [[ $(grep -cF "root.done();" "$1") -ge 6 ]]' _ "$V"
check "CodeRabbit and Graphite on #388: the choice is an entry (its id), never a row number" bash -c 'grep -qF "property var chosen: null" "$1" && grep -qF "root.rows.findIndex(r => r.entry && r.entry.id === root.chosen)" "$1" && grep -qF "root.choose(row.index);" "$1" && [[ $(grep -cE "root\.at = " "$1") == 1 ]]' _ "$V"
check "CodeRabbit on #388: a held Delete never forgets more than one, nor all" bash -c 'grep -qF "if (event.key === Qt.Key_Delete && event.isAutoRepeat) {" "$1"' _ "$V"
check "CodeRabbit on #388: Pause is reached by Tab and turned by Enter or Space, with the ring" bash -c 'sed -n "/id: pause$/,/MouseArea {/p" "$1" | grep -qF "activeFocusOnTab: true" && sed -n "/id: pause$/,/MouseArea {/p" "$1" | grep -qF "FocusRing {}" && sed -n "/id: pause$/,/MouseArea {/p" "$1" | grep -qF "event.key === Qt.Key_Space"' _ "$V"
check "SUPER+V in an open menu: the card goes alone, the keys to the picker (ADR 0342)" bash -c 'grep -qF "function onMenuAloneChanged()" "$1" && ! grep -qF "function onMenuPageChanged()" "$1"' _ "$LA"
check "the whole picture in the middle of the pane, room around it, never larger than it is, sharp and framed" bash -c 'sed -n "/id: picture$/,/^            }/p" "$1" | grep -qF "Math.min(1, parent.width * 0.84 / Math.max(1, w), parent.height * 0.84 / Math.max(1, h))" && sed -n "/id: picture$/,/^            }/p" "$1" | grep -qF "anchors.centerIn: parent" && sed -n "/id: picture$/,/^            }/p" "$1" | grep -qF "sourceSize.width: Math.ceil(width * Screen.devicePixelRatio)" && sed -n "/id: picture$/,/^            }/p" "$1" | grep -qF "width: picture.paintedWidth"' _ "$V"
check "SUPER+V opens Clipboard alone, the same key again closes it; Esc there closes" bash -c 'grep -qF "const alone = page === \"clipboard\" || page === \"emoji\" || page === \"symbols\";" "$1" && grep -qF "if (alone && Ui.launcherOpen && Ui.menuAlone && Ui.menuPage === page) {" "$1" && grep -qF "visible: !Ui.menuAlone" "$2" && grep -A3 -F "function closePage() {" "$2" | grep -qF "if (Ui.menuAlone) {" && grep -qF "menuAlone = false;" "$3"' _ "$ROOT/shell/shell.qml" "$LA" "$ROOT/shell/services/Ui.qml"
check "alone, the hidden strip lets go of the keys: they go to the page" bash -c 'grep -A8 -F "function onMenuAloneChanged()" "$1" | grep -qF "page.focusField();" && sed -n "/function railKey(event) {/,/^    }/p" "$1" | sed -n 2,3p | grep -qF "if (Ui.menuAlone)"' _ "$LA"
check "forgetting all asks twice, in words while it asks" bash -c 'grep -qF "if (!root.clearing) {" "$1" && grep -qF "Shift+Delete again forgets all but the pins" "$1" && grep -qF "visible: root.clearing" "$1"' _ "$V"
check "a key is masked in its row and kept out of sight until asked" bash -c 'grep -qF "\"Kept out of sight\"" "$1" && grep -qF "show.kind !== \"secret\" || root.reveal" "$1" && grep -qF "row.e.kind === \"secret\" ? \"\\u2022" "$1"' _ "$V"
check "words are shown as plain text, never as markup" bash -c '! grep -qE "textFormat: Text\\.(RichText|StyledText)" "$1" "$2"' _ "$V" "$ROOT/shell/launcher/clipboard/KindTile.qml"
check "SUPER+V opens the Clipboard tab, and the keys list says so" bash -c 'python3 -c "import json,sys; a=[x for x in json.load(open(sys.argv[1]))[\"actions\"] if x.get(\"id\")==\"menu:clipboard\"]; sys.exit(0 if a and a[0][\"key\"]==[\"SUPER\",\"V\"] and a[0][\"do\"]==\"shell:menu clipboard\" else 1)" "$1" && grep -qF "| \`SUPER+V\` | \`menu:clipboard\` |" "$2"' _ "$ROOT/system/usr/share/simurvan/actions.json" "$ROOT/docs/KEYBINDINGS.md"
check "simurvan clip is a command" bash -c 'grep -qF "Clip(ClipCmd)," "$1" && grep -qF "ClipCmd::Capture { what } => clip::capture_cmd(&what)," "$1"' _ "$ROOT/crates/simurvan-cli/src/main.rs"
check "ADR 0334: a notification's Copy tells the history first, and the history keeps each such copy as a secret" python3 - "$ROOT/shell/services/Notifications.qml" "$S" <<'PY'
import re, sys
n = open(sys.argv[1]).read()
body = n[n.index("function copy(text) {"):]
body = body[:body.index("\n    }\n")]
code = "\n".join(l.split("//")[0] for l in body.split("\n"))
assert 0 <= code.find("Clipboard.expectCode(text);") < code.find("Clipboard.copy({"), "expectCode must run before the clipboard write"
# ADR 0379 (review UI-22): the code reaches wl-copy on standard input,
# through the Clipboard's own writer, never as an argument (/proc/<pid>/cmdline).
assert "wl-copy" not in code, "a code must never be put on wl-copy's command line"
assert 'Clipboard.copy({ type: "text", mime: "text/plain;charset=utf-8", text: String(text) });' in code
c = open(sys.argv[2]).read()
for need in ("const e = Logic.asCode(got, root.codesCopied, now);", "root.codesCopied = Logic.pendingAfter(root.codesCopied, got, now);", ".concat([{ text: String(text), at: now }]);"):
    assert need in c, need
PY
check "ADR 0334: the record is written and indexed, and the CHANGELOG says it" bash -c 'ls "$1"/docs/adr/0334-*.md >/dev/null 2>&1 && grep -qF "0334-" "$1/docs/adr/README.md" && grep -qF "ADR 0334" "$1/CHANGELOG.md"' _ "$ROOT"
check "ADR 0329: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0329-what-you-copied.md" ]] && grep -qF "0329-what-you-copied.md" "$1/docs/adr/README.md"' _ "$ROOT"

echo "shell clipboard: $PASS passed, $FAIL failed"
((FAIL == 0))
