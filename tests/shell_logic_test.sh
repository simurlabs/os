#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# The shell's own logic, kept in plain JavaScript libraries the QML imports
# (.pragma library), run here with node against stand-ins for what the QML
# hands them: the login screen's PAM conversation (shell/greeter/
# Conversation.js, audit SH-M1) and the `simurvan wifi` argument lists the
# panel runs (shell/services/WifiArgs.js, audit SH-L5), and the login
# screen's layout (shell/greeter/Zafaran.js, ADR 0072). The QML that calls
# them is checked to call them. Needs node; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

# js FILE SCRIPT: SCRIPT run with FILE's functions in scope (its
# `.pragma library` line, which only QML reads, taken out); every
# `ok(name, bool)` it calls is one check, printed as "PASS|FAIL name".
js() {
    JS_CHECKS=$2 node - "$1" <<'EOF'
const fs = require("fs"), vm = require("vm");
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read " + process.argv[2]); process.exit(0); }
const ctx = { console };
vm.createContext(ctx);
// A library that does not load is one failed check, never none (review on #377).
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx); }
catch (e) { console.log("FAIL cannot load " + process.argv[2] + ": " + e); process.exit(0); }
ctx.ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
try { vm.runInContext(process.env.JS_CHECKS, ctx); }
catch (e) { console.log("FAIL " + e); }
EOF
}
tally() { # tally: count js's PASS/FAIL lines as checks
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf '%s\n' "$line" ;;
        esac
    done
}

# ---- SH-M1: the login screen's PAM conversation
C=$ROOT/shell/greeter/Conversation.js
GREETER=$ROOT/shell/greeter/Greeter.qml
tally < <(js "$C" '
// An ordinary login: the password answers the one prompt.
let c = start("hunter2");
let s = message(c, "Password: ", false, true);
ok("SH-M1: the first prompt gets the password", s.respond === "hunter2");
ok("SH-M1: ... and the password is not kept afterwards", c.password === "");
ok("SH-M1: a wrong password with nothing said: Wrong password", failure(c) === "Wrong password");

// pam_faillock: the account is locked, then the login fails.
c = start("right");
message(c, "Password: ", false, true);
s = message(c, "The account is locked due to 3 failed logins.", true, false);
ok("SH-M1: PAM error message is shown", s.show === "The account is locked due to 3 failed logins.");
message(c, "(10 minutes left to unlock)", false, false);
ok("SH-M1: the failure says what PAM said, not Wrong password",
   failure(c) === "The account is locked due to 3 failed logins. (10 minutes left to unlock)");

// An info message ("expires in 2 days") is shown, not dropped.
c = start("pw");
s = message(c, "Warning: your password will expire in 2 days.", false, false);
ok("SH-M1: an info message is shown too", s.show === "Warning: your password will expire in 2 days.");

// An expired password: a second prompt (pam_unix chauthtok) is never
// answered with an empty string; the login is given up with why.
c = start("old");
message(c, "Password: ", false, true);
message(c, "You are required to change your password immediately (administrator enforced).", true, false);
s = message(c, "Current password: ", false, true);
ok("SH-M1: a second prompt is never answered (no empty response)", s.respond === undefined);
ok("SH-M1: ... the login is cancelled, sending the person to the text login",
   typeof s.cancel === "string" && s.cancel.indexOf("Ctrl+Alt+F2") >= 0);
ok("SH-M1: ... with what PAM said", s.cancel.indexOf("required to change your password") >= 0);

// A second factor after the password: the same.
c = start("pw");
message(c, "Password: ", false, true);
s = message(c, "Verification code: ", true, true);
ok("SH-M1: a second factor: cancelled, its prompt named", s.respond === undefined && s.cancel.indexOf("Verification code:") >= 0);
')
check "SH-M1: Greeter.qml imports the conversation" grep -qF 'import "Conversation.js" as Conversation' "$GREETER"
check "SH-M1: Greeter.qml answers prompts only through it" bash -c '! grep -q "Greetd.respond(root.pending)" "$1" && grep -qF "Conversation.message(root.conversation" "$1"' _ "$GREETER"
check "SH-M1: a failed login shows the conversation's words, never a fixed Wrong password" bash -c '! grep -qF "root.fail(\"Wrong password\")" "$1" && grep -qF "root.fail(Conversation.failure(root.conversation))" "$1"' _ "$GREETER"
check "SH-M1: a cancelled login is cancelled at greetd" grep -qF 'Greetd.cancelSession();' "$GREETER"

# ---- RX-UI-7: a login greetd never answers is given up
tally < <(js "$C" '
ok("RX-UI-7: greetd silent for 90 s gives the login up", silenceMs() === 90000);
ok("RX-UI-7: ... and says so", silent() === "The login service did not answer");
')
# qml_block FILE NEEDLE: the brace-balanced block (a QML object or a
# function) that opens on, or nearest above, the first line holding NEEDLE;
# one trimmed line per line.
qml_block() {
    node -e '
const src = require("fs").readFileSync(process.argv[1], "utf8").split("\n");
let i = src.findIndex(l => l.includes(process.argv[2]));
while (i >= 0 && !src[i].trimEnd().endsWith("{")) i--;
if (i < 0) process.exit(1);
let depth = 0;
const out = [];
for (const l of src.slice(i)) {
    out.push(l.trim());
    for (const ch of l) depth += ch === "{" ? 1 : ch === "}" ? -1 : 0;
    if (depth === 0) break;
}
console.log(out.join("\n"));' "$1" "$2"
}
has_lines() { # has_lines TEXT LINE...: every LINE is a line of TEXT
    local text=$1 line
    shift
    for line in "$@"; do grep -qxF -- "$line" <<<"$text" || return 1; done
}
watch_block=$(qml_block "$GREETER" "id: authWatch" 2>/dev/null || true)
check "RX-UI-7: while greetd checks, a timer runs for Conversation.silenceMs()" \
    has_lines "$watch_block" "id: authWatch" "interval: Conversation.silenceMs()" 'running: root.phase === "auth"'
check "RX-UI-7: ... and when it runs out the login is given up as silent" \
    has_lines "$watch_block" "onTriggered: root.cancel(Conversation.silent())"
auth_block=$(qml_block "$GREETER" "function onAuthMessage(" 2>/dev/null || true)
check "RX-UI-7: every PAM message starts the wait again" \
    bash -c 'grep -A3 -F "if (root.phase !== \"auth\" || !root.conversation)" <<<"$1" | grep -qxF "authWatch.restart();"' _ "$auth_block"
cancel_block=$(qml_block "$GREETER" "function cancel(text)" 2>/dev/null || true)
check "RX-UI-7: giving up cancels at greetd, only while it checks" \
    has_lines "$cancel_block" 'if (phase !== "auth")' "return;" "Greetd.cancelSession();" "fail(text);"

# ---- RX-UI-16: greetd's own error text never reaches the screen
tally < <(js "$C" '
ok("RX-UI-16: any greetd error says Could not log in", greetdError() === "Could not log in");
')
error_block=$(qml_block "$GREETER" "function onError(text)" 2>/dev/null || true)
check "RX-UI-16: greetd's error goes to the journal and the screen says the conversation's words" \
    has_lines "$error_block" 'console.warn("greetd error: " + text);' "root.fail(Conversation.greetdError());"
check "RX-UI-16: ... and nothing in it hands greetd's text to the screen" \
    bash -c '[[ -n $1 ]] && ! grep -qE "fail\(.*text|message *=.*text" <<<"$1"' _ "$error_block"

# ---- ADR 0162: Esc gives a login being checked up (tests/greeter_keys_test.sh
# presses it on the field)
giveup_block=$(qml_block "$GREETER" "function giveUp()" 2>/dev/null || true)
check "0162: giving up cancels at greetd, only while it checks, and says nothing" \
    has_lines "$giveup_block" 'if (phase !== "auth")' "return;" "Greetd.cancelSession();" 'message = "";'
check "0162: ... and the field is back as before Return: the line empty, nothing of that login kept" \
    has_lines "$giveup_block" 'phase = "idle";' "conversation = null;" "seen = {};" "progress = 0;"
check "0162: ... no ember, no shiver: not a failure" bash -c '! grep -qE "fail\(|rejected\(\)|failures" <<<"$1"' _ "$giveup_block"
check "0162: the field's Esc gives the login up" grep -qxF "                    onCancel: root.giveUp()" "$GREETER"

# ---- SH-L5: a network name is never read as an option
# simurvan's argument parser (clap) takes "-Guest" for an unknown option
# (exit 2) and "--help" for its help (exit 0, so the panel showed success
# and joined nothing), unless the name comes after "--".
W=$ROOT/shell/services/WifiArgs.js
STATUS=$ROOT/shell/services/Status.qml
tally < <(js "$W" '
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
ok("SH-L5: connect puts the name after --",
   same(connect("-Guest", false), ["wifi", "connect", "--", "-Guest"]));
ok("SH-L5: connect with a password: --password-stdin, then --, then the name",
   same(connect("--help", true), ["wifi", "connect", "--password-stdin", "--", "--help"]));
ok("SH-L5: forget puts the name after --",
   same(forget("--help"), ["wifi", "forget", "--", "--help"]));
ok("SH-L5: an ordinary name is passed as it is",
   same(connect("Home", false), ["wifi", "connect", "--", "Home"]) && same(forget("Home"), ["wifi", "forget", "--", "Home"]));
// Whatever the name, it is the last argument and the one before it is "--":
// nothing after "--" is an option, and nothing before it came from the name.
const names = ["-", "--", "-G", "--password-stdin", "-- x", "Cafe -h", "--=x"];
ok("0187: an enterprise network: the user name, the method and the domain, each one argument",
   same(connect("Corp", true, { identity: "-saman", eap: "ttls", domain: "corp.example" }),
        ["wifi", "connect", "--password-stdin", "--identity=-saman", "--eap=ttls", "--domain=corp.example", "--", "Corp"]));
ok("0187: an enterprise network with no domain is PEAP unless told",
   same(connect("Corp", true, { identity: "saman" }), ["wifi", "connect", "--password-stdin", "--identity=saman", "--eap=peap", "--", "Corp"]));
ok("SH-L5: every name is the last argument, straight after --",
   names.every(n => [connect(n, false), connect(n, true), connect(n, true, { identity: n }), forget(n)].every(a =>
       a.length >= 2 && a[a.length - 1] === n && a[a.length - 2] === "--" && a.indexOf("--") === a.length - 2)));
')
check "SH-L5: Status.qml imports the argument lists" grep -qF 'import "WifiArgs.js" as WifiArgs' "$STATUS"
check "SH-L5: Status.qml connects and forgets only through them" bash -c 'grep -qF "WifiArgs.connect(ssid, password !== undefined, enterprise)" "$1" && grep -qF "WifiArgs.forget(ssid)" "$1"' _ "$STATUS"
check "SH-L5: no Wi-Fi argument list of Status.qml puts a name before --" bash -c '! grep -qE "\[\"wifi\", \"(connect|forget)\"" "$1"' _ "$STATUS"
# Audit UI-11: the Wi-Fi page passed its password field as it was, so an
# empty field was still a password (Status.qml adds --password-stdin for
# anything but undefined) and an open hidden network got "needs a
# password". An empty field is no password.
WP=$ROOT/shell/panels/wifi/WifiPage.qml
# An enterprise network (ADR 0187) always has its password: the only other
# call, inside `if (Ui.wifiEnterprise)`.
check "UI-11: the Wi-Fi page sends a password only when one was typed" bash -c 'grep -qxF "            Status.connect(ssid, passField.text !== \"\" ? passField.text : undefined);" "$1" && [ "$(grep -c "Status.connect(" "$1")" = 2 ] && grep -qxF "        if (Ui.wifiEnterprise) {" "$1"' _ "$WP"

# ---- ADR 0072: the login screen's layout, the boot screen's (Zafaran.js)
Z=$ROOT/shell/greeter/Zafaran.js
tally < <(js "$Z" '
const sizes = [[1024, 768], [1280, 800], [1920, 1080], [3840, 2160], [2560, 1080], [800, 1280]];
ok("0072: the bird is a third of the height, never wider than half the width, on every screen",
   sizes.every(([w, h]) => { const l = layout(w, h); return l.height <= h * 0.34 + 1 && l.width <= w * 0.5 + 1 && l.height >= Math.min(h * 0.34, w * 0.5 * birdH / birdW) - 2; }));
ok("0072: the bird is centred, a little above the middle",
   sizes.every(([w, h]) => { const l = layout(w, h); return Math.abs(l.x + l.width / 2 - w / 2) <= 1 && l.y + l.height / 2 < h / 2; }));
ok("0072: the field is under the bird, on the screen, the longest line on it",
   sizes.every(([w, h]) => { const l = layout(w, h);
       return l.dotY > l.y + l.height && l.lineY > l.dotY + l.dot / 2 && l.lineY + l.gap + 20 < h &&
              w / 2 - l.lineMax / 2 >= 0 && w / 2 + l.lineMax / 2 <= w; }));
ok("0072 (2026-12-10): no place for a lock or an eye",
   sizes.every(([w, h]) => { const l = layout(w, h); return !("lockX" in l) && !("eyeX" in l) && !("iconY" in l); }));
ok("0072: one picture at any scale: twice the screen is twice the field",
   (() => { const a = layout(1920, 1080), b = layout(3840, 2160); return Math.abs(b.lineY - 2 * a.lineY) <= 2 && Math.abs(b.icon - 2 * a.icon) <= 1 && Math.abs(b.dot - 2 * a.dot) <= 1; })());
const l = layout(1280, 800);
// ADR 0179 amends 0081: plain dots, one a character, well clear of the bird.
ok("0179: the field stands clear of the bird: the gap to the top of the dots is more than a third of the height of the bird",
   sizes.every(([w, h]) => { const m = layout(w, h); return m.dotY - m.dot / 2 - (m.y + m.height) >= m.height / 3; }));
ok("0179: the dots are small, round and evenly spaced, the line one length",
   sizes.every(([w, h]) => { const m = layout(w, h); return m.dot >= 6 && m.dot <= m.width * 0.03 + 1 && m.dotStep >= 1.8 * m.dot && m.lineRest === m.lineMax && m.dotsMax >= 8; }));
ok("0179: nothing typed, no dot", dots(l, 1280, 0).length === 0);
ok("0179: one dot a character, centred on the screen",
   [1, 2, 5, 6, 9].every(n => { const d = dots(l, 1280, n); const mid = (d[0] + d[n - 1] + l.dot) / 2;
       return d.length === n && Math.abs(mid - 640) <= 1 && d.every((x, i) => i === 0 || x - d[i - 1] === l.dotStep); }));
ok("0179: never more dots than the line holds, and every dot over the line",
   sizes.every(([w, h]) => { const m = layout(w, h), d = dots(m, w, 1000);
       return d.length === m.dotsMax && d[0] >= w / 2 - m.lineMax / 2 && d[d.length - 1] + m.dot <= w / 2 + m.lineMax / 2 + 1; }));
ok("0179: the wing is gone (no feather, no pattern)",
   typeof wingLight === "undefined" && typeof wingPlaces === "undefined" && typeof lineWidth === "undefined" && !("featherY" in l));
ok("0179: the hairline is still, at a quiet strength", lineAlpha > 0.4 && lineAlpha < 0.8);
ok("0081: Tab shows the password in about 120 ms", revealMs >= 80 && revealMs <= 160);
ok("0081: a letter says how Caps Lock is, by its case against Shift",
   capsFrom("A", false) === true && capsFrom("a", false) === false && capsFrom("A", true) === false && capsFrom("a", true) === true &&
   capsFrom("\u0628", false) === null && capsFrom("1", true) === null && capsFrom("", false) === null && capsFrom("ab", false) === null && capsFrom(undefined, false) === null);
const kb = (main, keymap, caps) => ({ name: main ? "at-translated-set-2-keyboard" : "power-button", main: main, active_keymap: keymap, capsLock: caps });
const devices = (...k) => JSON.stringify({ mice: [], keyboards: k });
ok("0081: the layout the screen started with is the first of the machine: nothing to say",
   (k => k.base === "English (US)" && k.other === "" && k.caps === false)(keyboard(devices(kb(false, "English (US)", false), kb(true, "English (US)", false)), "")));
ok("0081: another layout is named",
   (k => k.base === "English (US)" && k.other === "Persian")(keyboard(devices(kb(true, "Persian", false)), "English (US)")));
ok("0081: ... the main keyboard, not another device",
   keyboard(devices(kb(false, "Persian", true), kb(true, "English (US)", false)), "English (US)").other === "" &&
   keyboard(devices(kb(false, "Persian", true), kb(true, "English (US)", false)), "English (US)").caps === false);
ok("0081: Caps Lock as Hyprland says", keyboard(devices(kb(true, "English (US)", true)), "").caps === true && keyboard(devices(kb(true, "English (US)", false)), "").caps === false);
ok("0081: what Hyprland did not say says nothing",
   ["", "not json", "{}", devices(), devices({ main: true }), devices({ main: true, active_keymap: "English (US)" })].every(j => (k => k.other === "" && k.caps === null && k.base === "English (US)")(keyboard(j, "English (US)"))));
ok("0081: the hint: only what is so", hint(false, "") === "" && hint(true, "") === "Caps Lock" && hint(false, "Persian") === "Persian" && hint(true, "Persian") === "Caps Lock \u00b7 Persian");
ok("UI-6: a wrong password is said in words, not by colour and motion alone", failureWords("Wrong password") === "Wrong password" && failureWords("  Wrong password\n") === "Wrong password");
ok("0072: what PAM said is shown", failureWords("The account is locked due to 3 failed logins.") === "The account is locked due to 3 failed logins.");
ok("0072: the text login a second prompt needs is shown", failureWords("This account needs the text login (Ctrl+Alt+F2)").indexOf("Ctrl+Alt+F2") >= 0);
// ADR 0082: the light of the hour, by the local clock.
const at = (h, m) => hourLight(h * 60 + (m || 0));
const near1 = (x, y) => Math.abs(x - y) < 1e-9;
const pure = (l, n) => near1(l[n], 1) && hourNames.every(k => k === n || l[k] === 0);
ok("0082: the palette Saman chose (bird, halo, strength)",
   hours.dawn.bird === "#F1D69C" && hours.dawn.halo === "#EFC98A" && hours.dawn.glow === 0.52 &&
   hours.day.bird === saffron && hours.day.halo === saffron && hours.day.glow === 0.62 &&
   hours.dusk.bird === "#E0995A" && hours.dusk.halo === "#E28A48" && hours.dusk.glow === 0.68 &&
   hours.night.bird === "#B77A52" && hours.night.halo === "#C2623A" && hours.night.glow === 0.50);
ok("0082: the night bird is #CC8758 at 0.88 over the night, baked opaque",
   [0, 1, 2].every(k => { const hx = c => parseInt(c.slice(1 + 2 * k, 3 + 2 * k), 16); return Math.round(0.88 * hx("#CC8758") + 0.12 * hx(night)) === hx(hours.night.bird); }));
ok("0082: each band at its hours", pure(at(0), "night") && pure(at(3), "night") && pure(at(4, 30), "night") && pure(at(5, 30), "dawn") && pure(at(6), "dawn") &&
   pure(at(7), "dawn") && pure(at(8, 30), "day") && pure(at(12), "day") && pure(at(16, 30), "day") && pure(at(17, 30), "dusk") && pure(at(18), "dusk") &&
   pure(at(19), "dusk") && pure(at(20, 30), "night") && pure(at(23, 59), "night") && pure(hourLight(1440), "night"));
ok("0082: half way between two keys, half of each (smoothstep)",
   near1(at(5).night, 0.5) && near1(at(5).dawn, 0.5) && near1(at(7, 45).dawn, 0.5) && near1(at(7, 45).day, 0.5) &&
   near1(at(17).day, 0.5) && near1(at(17).dusk, 0.5) && near1(at(19, 45).dusk, 0.5) && near1(at(19, 45).night, 0.5));
const day = Array.from({ length: 1441 * 4 }, (_, i) => hourLight(i / 4));
ok("0082: every minute of the day: the weights sum to 1, at most two not zero, none outside 0..1",
   day.every(l => near1(hourNames.reduce((a, n) => a + l[n], 0), 1) && hourNames.filter(n => l[n] > 0).length <= 2 && hourNames.every(n => l[n] >= 0 && l[n] <= 1)));
ok("0082: the light never jumps: no weight moves more than 2 % in a quarter of a minute",
   day.every((l, i) => i === 0 || hourNames.every(n => Math.abs(l[n] - day[i - 1][n]) <= 0.02)));
ok("0082: the strength of the halo is the weighted mix", near1(at(12).glow, 0.62) && near1(at(17).glow, 0.65) && near1(at(0).glow, 0.5));
ok("0082: any minute, before midnight or after, is a minute of the day", near1(hourLight(-60).night, 1) && near1(hourLight(1440 + 12 * 60).day, 1));
ok("0082: the minute of a Date, by its local clock", minuteOf(new Date(2026, 11, 10, 17, 30, 30)) === 17 * 60 + 30.5);
ok("0082: no hour is the saffron of the boot screen, its halo at 0.6", (l => l.day === 1 && l.dawn + l.dusk + l.night === 0 && l.glow === bootGlow && bootGlow === 0.6)(bootLight()));
const mixOf = l => { let c = { day: 1 }; const L = birdLayers(l); ["dawn", "dusk", "night"].forEach((n, i) => { for (const k in c) c[k] *= 1 - L[i]; c[n] = (c[n] || 0) + L[i]; }); return c; };
ok("0082: the birds over the saffron one make the mix exactly, every minute of the day",
   day.every(l => { const c = mixOf(l); return hourNames.every(n => Math.abs((c[n] || 0) - l[n]) < 1e-9); }));
ok("0082: one light alone: its bird at full, the halo raised by nothing",
   hourNames.every(n => { const w = {}; w[n] = 1; const l = mixLight(w); return near1(haloGain(l), 1) && (n === "day" ? birdLayers(l).every(x => x === 0) : birdLayers(l)[["dawn", "dusk", "night"].indexOf(n)] === 1); }));
ok("0082: two halos half each are raised to the strength of one halo (at its typical alpha)",
   (l => { const g = haloGain(l), a = haloRef; return g > 1 && near1((1 - Math.pow(1 - 0.5 * a, 2)) * g, a); })(at(17)));
ok("0082: the light moves slower than the bird breathes (4 s)", lightMs >= 4000 && lightMs <= 15000);
')
check "0072: Greeter.qml lays the screen out with Zafaran.js" bash -c 'grep -qF "import \"Zafaran.js\" as Z" "$1" && grep -qF "Z.layout(width, height)" "$1" && grep -qF "Z.failureWords(root.message)" "$1"' _ "$GREETER"

# ---- ADR 0074: from Return to the desktop, one line filled by what happened
H=$ROOT/shell/greeter/Handoff.js
tally < <(js "$H" '
const all = {}; for (const s of steps) all[s.name] = true;
const sum = steps.reduce((a, s) => a + s.weight, 0);
ok("0074: the steps weigh one in all", Math.abs(sum - 1) < 1e-9);
ok("0074: nothing seen, an empty line", progress({}) === 0 && progress(null) === 0);
ok("0074: every step seen, a full line", progress(all) === 1 && complete(all));
ok("0074: one step short is not complete", (() => { const s = Object.assign({}, all); delete s.rail; return !complete(s) && progress(s) < 1; })());
ok("0074: a name that is no step counts nothing", progress({ nonsense: true }) === 0);
ok("0074: the login screen sees the first steps, in that order",
   greeterSteps.join() === "accepted,launched" && steps[0].name === "accepted" && steps[1].name === "launched");
ok("0074: the greeter hands on less than a fifth: the start of the desktop is the rest",
   progress({ accepted: true, launched: true }) > 0 && progress({ accepted: true, launched: true }) < 0.2);
ok("0074: the line never shrinks, whatever order the steps come in",
   shown(0.6, { accepted: true }) === 0.6 && shown(0.1, { accepted: true, launched: true }) === progress({ accepted: true, launched: true }));
ok("0074: the desktop is complete only with its wallpaper, island and rail",
   ["wallpaper", "island", "rail", "compositor", "shell", "theme"].every(n => steps.some(s => s.name === n)));
ok("0074: the track is the hairline at rest", trackWidth({ lineRest: 120.7 }) === 120);
ok("0074: the cross-fade is 250 ms, none when motion is reduced", fadeDuration(160) === 250 && fadeDuration(0) === 0);
ok("0074: the fill follows quickly, at once when motion is reduced", fillDuration(160) > 0 && fillDuration(160) <= 300 && fillDuration(0) === 0);
ok("0074: a cover never waits more than 8 s", coverLimit === 8000);
ok("0079: a picture is named for the screen size, its ratio and the art", coverKey(1280, 800, 1) === "1280x800-s1-" + coverArt && coverKey(1280, 800, 2) === "1280x800-s2-" + coverArt && coverKey(2048, 1152, 1.25) === "2048x1152-s1.25-" + coverArt);
ok("0079: ... never with an @ (Qt reads @2x in a name as a ratio)", coverKey(1280, 800, 2).indexOf("@") < 0);
ok("0079: ... sizes and ratios that differ give names that differ", coverKey(1280, 800, 1) !== coverKey(1280, 801, 1) && coverKey(1280, 800, 1) !== coverKey(1280, 800, 1.5));
ok("0358: a tinted picture is named for its tint too; untinted names are as before", coverKey(1280, 800, 1, { tinted: true, accent: "#7AA2F7" }) === "1280x800-s1-" + coverArt + "-7AA2F7" && coverKey(1280, 800, 1, { tinted: false, accent: "#D9B66C" }) === coverKey(1280, 800, 1) && coverKey(1280, 800, 1, { tinted: true, accent: "#7AA2F7" }) !== coverKey(1280, 800, 1, { tinted: true, accent: "#86A8FF" }));
ok("0358: ... and never from anything but #RRGGBB", coverKey(1280, 800, 1, { tinted: true, accent: "../x" }) === coverKey(1280, 800, 1));
ok("0079: its files: the picture, the strip, and the names written first",
   (f => f.picture === "/d/cover-k.ppm" && f.strip === "/d/strip-k.ppm" && f.partPicture === "/d/part-cover-k.ppm" && f.partStrip === "/d/part-strip-k.ppm")(coverFiles("/d", "k")));
ok("0079: the strip is the track, one row, centred under the bird",
   (r => r.width === trackWidth({ lineRest: 120.7 }) && r.height === 1 && r.x === Math.round(1280 / 2 - 120 / 2) && r.y === 610)(stripRect(1280, { lineRest: 120.7, lineY: 610 })));
ok("0079: a picture pixels: the screen size times its ratio", (p => p.width === 2560 && p.height === 1600)(coverPixels(1280, 800, 2)) && (p => p.width === 1280 && p.height === 800)(coverPixels(1280, 800, 1)));
ok("0079: their place", coverDir === "/run/simurvan/cover");
')
# ---- ADR 0160: the login screen and the cover on another screen than the
# laptop's own panel when one is on (a docked laptop, its lid closed)
tally < <(js "$ROOT/shell/greeter/Screens.js" '
const scr = (name, x, y) => ({ name: name, x: x, y: y });
ok("0160: a laptop panel by its connector", internal("eDP-1") && internal("LVDS-1") && internal("DSI-1"));
ok("0160: ... and nothing else", !internal("DP-1") && !internal("HDMI-A-1") && !internal("Virtual-1") && !internal("") && !internal(undefined));
ok("0160: no screen, none", primary([]) === null);
ok("0160: one screen is the one", primary([scr("eDP-1", 0, 0)]).name === "eDP-1");
ok("0160: a docked laptop: the other screen, though the panel is at 0,0",
   primary([scr("eDP-1", 0, 0), scr("DP-1", 1920, 0)]).name === "DP-1");
ok("0160: ... in either order", primary([scr("HDMI-A-1", 1536, 0), scr("eDP-1", 0, 0)]).name === "HDMI-A-1");
ok("0160: two other screens: the top left of them",
   primary([scr("eDP-1", 0, 0), scr("DP-2", 3840, 0), scr("DP-1", 1920, 0)]).name === "DP-1");
ok("0160: no laptop panel: the top left, not the first listed",
   primary([scr("DP-2", 1920, 0), scr("DP-1", 0, 0)]).name === "DP-1" && primary([scr("DP-1", 0, 900), scr("DP-2", 0, 0)]).name === "DP-2");
ok("0160: only laptop panels: the top left", primary([scr("eDP-2", 1920, 0), scr("eDP-1", 0, 0)]).name === "eDP-1");
')
# ADR 0079: the art's version in a picture's name is the hash of everything
# the picture is drawn from: change any of it and the name changes, so a
# picture made by other code is never shown (update coverArt in Handoff.js
# to the hash this prints).
art=$(cd "$ROOT/shell/greeter" && { cat art/halo-hd.png art/simurgh.svg art/gilt.svg art/line.png CoverScene.qml Line.qml Simurgh.qml Zafaran.js; grep -v '^var coverArt = ' Handoff.js; } | sha256sum | cut -c1-12)
check "0079: Handoff.coverArt is the hash of what the cover's picture is drawn from ($art)" grep -qxF "var coverArt = \"$art\";" "$H"
C2=$ROOT/shell/greeter/HandoffCover.qml
CF=$ROOT/shell/greeter/CoverFace.qml
CS=$ROOT/shell/greeter/CoverScene.qml
check "0079: the cover's face on every screen, faded with the cover's strength" bash -c 'grep -A3 "    CoverFace {" "$1" | grep -qF "opacity: root.strength" || grep -A4 "CoverFace {" "$1" | grep -qF "opacity: root.strength"' _ "$C2"
check "0079: the cover looks for the strip before its first frame, on the first screen" bash -c 'grep -qF "path: win.primary ? face.files.strip : \"\"" "$1" && grep -qF "onLoaded: face.found = true" "$1" && grep -A3 "Component.onCompleted: {" "$1" | grep -qF "stripFile.text();"' _ "$C2"
check "0079: the speed line says which first frame it was (cover=picture|drawn)" bash -c 'grep -qF "\" cover=\" + root.coverWay" "$1" && grep -qF "root.coverWay = face.shown ? \"picture\" : \"drawn\";" "$1"' _ "$C2"
check "0079: the picture is shown at once, pixel for pixel, opaque" bash -c '[ "$(grep -c "asynchronous: false" "$1")" -eq 2 ] && [ "$(grep -c "smooth: false" "$1")" -eq 2 ] && [ "$(grep -c "cache: false" "$1")" -eq 2 ] && ! grep -q "mipmap" "$1"' _ "$CF"
check "0079: ... only when both are whole and the size they must be" bash -c 'grep -qF "picture.sourceSize.width === pixels.width && picture.sourceSize.height === pixels.height" "$1" && grep -qF "strip.sourceSize.width === Math.round(row.width * ratio) && strip.sourceSize.height === Math.round(ratio)" "$1"' _ "$CF"
check "0079: ... and otherwise the same picture, drawn" bash -c 'grep -qF "active: face.decided && !face.shown" "$1" && grep -A1 "active: face.decided && !face.shown" "$1" | grep -qF "anchors.fill: parent" && grep -qF "sourceComponent: CoverScene {" "$1"' _ "$CF"
check "0079: the scene drawn once into a texture and shown pixel for pixel (on the GPU; under a software scene graph, whose layer draws nothing at a ratio other than 1, QPainter draws it alike without one)" bash -c 'grep -qx "    layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software" "$1" && grep -qx "    layer.smooth: false" "$1"' _ "$CS"
check "0074: the cover fills from Handoff.js and leaves when complete" bash -c 'grep -qF "progress = H.shown(progress, seen)" "$1" && grep -qF "H.complete(seen)" "$1"' _ "$C2"
check "0074: the cover only in a session greetd started, once" bash -c 'grep -qF "Quickshell.env(\"SIMURVAN_HANDOFF\") === \"1\"" "$1" && grep -qF "/simurvan-handoff-done" "$1"' _ "$C2"
# Audit UI-10: the mark is never looked for or left in /tmp, where any
# local user could make it; with no runtime directory the handoff counts
# as done (no cover), as look.lua does.
check "UI-10: the cover's mark only in the runtime directory, never /tmp" bash -c '! grep -qF "\"/tmp\"" "$1" && grep -qxF "    readonly property string runDir: Quickshell.env(\"XDG_RUNTIME_DIR\") || \"\"" "$1"' _ "$C2"
check "UI-10: ... none: the handoff counts as done, no mark read or left" bash -c 'grep -qxF "    property bool done: root.runDir === \"\"" "$1" && grep -qF "path: root.runDir !== \"\" ? root.runDir + \"/simurvan-handoff-done\" : \"\"" "$1" && grep -qF "if (root.runDir !== \"\")" "$1"' _ "$C2"
check "0074: one cover layer, at the top, taking no input" bash -c 'grep -qF "WlrLayershell.namespace: \"simurvan-cover\"" "$1" && grep -qF "WlrLayer.Overlay" "$1" && grep -qF "mask: Region {}" "$1" && grep -qF "WlrKeyboardFocus.None" "$1"' _ "$C2"
check "0074: one monotonic fade, from 1 to 0" bash -c 'grep -A4 "id: fadeOut" "$1" | grep -qF "from: 1" && grep -A5 "id: fadeOut" "$1" | grep -qF "to: 0"' _ "$C2"
check "0074: it logs the speed line when the desktop is on the screen" bash -c 'grep -qF "\"SIMURVAN-HANDOFF enter-to-desktop=\"" "$1" && grep -qF "\"systemd-cat\", \"-t\", \"simurvan-handoff\"" "$1" && grep -qF "onFinished: root.revealed()" "$1"' _ "$C2"
# The login bench (tests/e2e/bench-guest.sh) reads Return to the desktop's
# first frame from the same line: first=, when the cover's first frame was
# swapped on every screen (Ui.coverDrawn), never a step of the line.
check "the speed line says when the desktop's first frame was on every screen (first=)" bash -c 'grep -qF "\" first=\" + first" "$1" && grep -qF "const drawn = Ui.handoffAt.drawn;" "$1" && grep -A2 "Object.keys(n).length >= Quickshell.screens.length) {" "$2" | grep -qF "root.handoffAt = Object.assign({}, root.handoffAt, { drawn: Date.now() });"' _ "$C2" "$ROOT/shell/services/Ui.qml"
check "0074: logout fades the cover in, then Hyprland exits" bash -c 'grep -A9 "id: fadeIn" "$1" | grep -qF "onFinished: leave.running = true" && grep -qF "command: [\"hyprctl\", \"dispatch\", \"hl.dsp.exit()\"]" "$1"' _ "$C2"
check "0074: the power page logs out through the cover" grep -qF 'Ui.logout();' "$ROOT/shell/panels/power/PowerPage.qml"
check "0074: the shell starts the wallpaper and the cover" bash -c 'grep -qF "Wallpaper {}" "$1" && grep -qF "HandoffCover {}" "$1"' _ "$ROOT/shell/shell.qml"
check "0074: the wallpaper, the island and the rail each say they are up" bash -c 'grep -qF "Ui.handoffScreen(\"wallpaper\")" "$1" && grep -qF "Ui.handoffScreen(\"island\")" "$2" && grep -qF "Ui.handoffScreen(\"rail\")" "$3"' _ "$ROOT/shell/bar/Wallpaper.qml" "$ROOT/shell/bar/Bar.qml" "$ROOT/shell/bar/Rail.qml"
check "0074: the wallpaper is the theme's base, under everything" bash -c 'grep -qF "color: shown ? Theme.base : \"transparent\"" "$1" && grep -qF "WlrLayer.Background" "$1" && grep -qF "\"simurvan-wallpaper\"" "$1"' _ "$ROOT/shell/bar/Wallpaper.qml"
# ADR 0074, amended 2026-12-09 (ISO E2E dual-boot run 48300568058: the
# wallpaper's light, then the cover): nothing lighter than the cover before it.
WP=$ROOT/shell/bar/Wallpaper.qml
UI=$ROOT/shell/services/Ui.qml
check "0074: the wallpaper's colour waits for the cover (Ui.desktopHeld)" grep -qxF '    readonly property bool shown: Theme.ready && !Ui.desktopHeld' "$WP"
check "0074: ... and it says it is up only once that colour is there" bash -c 'grep -A2 "function tell()" "$1" | grep -qF "if (!told && shown) {" && grep -qF "onShownChanged: tell()" "$1" && ! grep -qF "Theme.ready ? Theme.base" "$1"' _ "$WP"
check "0074: a session greetd started holds the desktop from the shell's start" grep -qxF '    property bool desktopHeld: Quickshell.env("SIMURVAN_HANDOFF") === "1"' "$UI"
check "0074: it lets go once the cover has drawn on every screen" bash -c 'grep -A9 "function coverDrawn(screenName)" "$1" | grep -qF "Object.keys(n).length >= Quickshell.screens.length" && grep -A9 "function coverDrawn(screenName)" "$1" | grep -qF "root.desktopHeld = false;"' _ "$UI"
check "0074: the cover says so when its window swaps its first frame" bash -c 'grep -qF "target: face.Window.window" "$1" && grep -A3 "function onFrameSwapped()" "$1" | grep -qF "Ui.coverDrawn(win.modelData.name);" && grep -qx "import QtQuick.Window" "$1"' _ "$C2"
check "0074: no cover, or a cover past its first phase, holds nothing back" bash -c 'grep -B2 -A1 "Ui.releaseDesktop();" "$1" | grep -qF "No cover" && grep -A3 "onPhaseChanged: {" "$1" | grep -qF "if (phase !== \"up\")"' _ "$C2"

check "0074: Hyprland never animates the cover or the wallpaper (the cover fades by itself)" bash -c 'grep -qxF "hl.layer_rule({ name = \"simurvan-cover\", match = { namespace = \"^simurvan-cover\$\" }, no_anim = true })" "$1" && grep -qF "namespace = \"^simurvan-wallpaper\$\" }, no_anim = true" "$1"' _ "$ROOT/system/usr/share/simurvan/hypr/look.lua"

# ---- UI-5: who can log in (shell/greeter/People.js), and a username typed
P=$ROOT/shell/greeter/People.js
tally < <(js "$P" '
const passwd = [
  "root:x:0:0::/root:/usr/bin/bash",
  "saman:x:1000:1000:Saman Shirdel,,,:/home/saman:/usr/bin/bash",
  "svc:x:1001:1001::/srv:/usr/bin/nologin",
  "ftp:x:1002:1002::/srv:/bin/false",
  "odd:x:1003:1003::/home/odd:/opt/shells/notfalse",
  "homed:x:60123:60123:Home D:/home/homed:/bin/zsh",
  "dyn:x:61500:61500::/:/bin/sh",
  "nobody:x:65534:65534::/:/usr/bin/nologin",
  "big:x:70000:70000::/:/bin/sh",
  "saman:x:1000:1000:again:/home/saman:/usr/bin/bash",
  "bad:x:abc:1::/:/bin/sh",
  "short:x:1004",
  ""
].join("\n");
const p = parse(passwd);
ok("UI-5: regular accounts with a login shell, in order, each once", JSON.stringify(p.map(u => u.name)) === JSON.stringify(["saman", "odd", "homed"]));
ok("UI-5: a systemd-homed account (uid 60001-60513) is a person", p.some(u => u.name === "homed" && u.display === "Home D"));
ok("UI-5: the display is the full name, first part", p[0].display === "Saman Shirdel");
ok("UI-5: a shell whose name only ends in false is a shell", loginShell("/opt/shells/notfalse") && !loginShell("/bin/false") && !loginShell("/usr/sbin/nologin") && !loginShell("nologin"));
ok("UI-5: no dynamic, container, nobody or out-of-range account", !regularUid(61500) && !regularUid(65534) && !regularUid(60000) && !regularUid(70000) && !regularUid(999) && regularUid(1000) && regularUid(60513));
ok("UI-5: nothing listed from an empty text", parse("").length === 0);
ok("UI-5: a typed name is trimmed", typedName("  dana  ") === "dana");
ok("UI-5: SSSD user@domain and dotted names are names", typedName("dana@corp.example") === "dana@corp.example" && typedName("first.last") === "first.last");
ok("UI-5: no name with a space, colon, slash or control character", typedName("a b") === "" && typedName("a:b") === "" && typedName("../x") === "" && typedName("a\tb") === "" && typedName("") === "" && typedName("x".repeat(257)) === "");
ok("UI-5: no one listed: the field says to type a username", nameWords(0) === "Type your username");
ok("UI-5: after Ctrl+U: how to go back", nameWords(2) === "Type a username (Ctrl+U: back to the list)");
')
GQ5=$ROOT/shell/greeter/Greeter.qml
HL5=$ROOT/shell/greeter/Hairline.qml
check "UI-5: the login screen reads the people through People.js" bash -c 'grep -qx "import \"People.js\" as People" "$1" && grep -qF "root.users = People.parse(text())" "$1"' _ "$GQ5"
check "UI-5: ... from systemd's user database once its first frame is on the screen" bash -c 'grep -qF "command: [\"userdbctl\", \"--output=classic\", \"--no-pager\", \"--no-legend\", \"user\"]" "$1" && grep -A8 "function sayDrawn()" "$1" | grep -qF "userdb.running = true;"' _ "$GQ5"
check "UI-5: a username is asked when no one is listed, or after Ctrl+U" bash -c 'grep -qF "readonly property bool askingName: phase === \"idle\" && (users.length === 0 || nameAsked) && typedName === \"\"" "$1" && grep -qF "onAskName: root.askName()" "$1"' _ "$GQ5"
check "UI-5: the field can take a username (Ctrl+U asks for one)" bash -c 'grep -qF "property bool askingName: false" "$1" && grep -qF "signal askName" "$1" && grep -qF "event.key === Qt.Key_U && (event.modifiers & Qt.ControlModifier)" "$1"' _ "$HL5"

# ---- UI-6 (ADR 0135): what a screen reader is told
HL6=$ROOT/shell/greeter/Hairline.qml
check "UI-6: the login field is an editable text named for what it asks, a password edit while hidden" bash -c 'grep -qxF "        Accessible.role: Accessible.EditableText" "$1" && grep -qxF "        Accessible.name: field.askingName ? \"Username\" : field.person !== \"\" ? \"Password for \" + field.person : \"Password\"" "$1" && grep -qxF "        Accessible.passwordEdit: echoMode === TextInput.Password" "$1"' _ "$HL6"
check "UI-6: ... and its description is the words under the line (Wrong password)" grep -qxF "        Accessible.description: field.words" "$HL6"
check "UI-6: the words under the line are drawn in parchment" bash -c 'grep -A8 "        text: field.words" "$1" | grep -qxF "        color: Z.parchment"' _ "$HL6"
# Every control has a role and a name; the ones with no words of their own
# take a label, and every place that uses one gives it.
tally < <(SHELL_DIR=$ROOT/shell node - <<'JS'
const fs = require("fs"), path = require("path");
const dir = process.env.SHELL_DIR;
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
const comp = n => fs.readFileSync(path.join(dir, "components", n + ".qml"), "utf8");
const names = { Button: 'label !== "" ? label : text', Toggle: "label", Segmented: "label", SliderRow: "label", ListRow: "title", Field: "root.placeholder", Pill: "label", BarCell: "label", IconButton: "label" };
for (const [n, name] of Object.entries(names)) {
    const t = comp(n);
    ok("UI-6: " + n + " has an accessible role", /^\s+Accessible\.role: Accessible\.\w+$/m.test(t));
    ok("UI-6: " + n + " is named by " + name, t.split("\n").some(l => l.trim() === "Accessible.name: " + name));
}
const header = comp("PageHeader");
ok("UI-6: PageHeader's back arrow is a button named Back", /Accessible\.role: Accessible\.Button\n\s+Accessible\.name: "Back"\n\s+Accessible\.onPressAction: root\.back\(\)/.test(header));
ok("UI-6: PageHeader's title is a heading", /Accessible\.role: Accessible\.Heading\n\s+Accessible\.name: root\.title/.test(header));
// Each use of a control with no words of its own sets its label.
const files = [];
const walk = d => fs.readdirSync(d, { withFileTypes: true }).forEach(e => e.isDirectory() ? walk(path.join(d, e.name)) : e.name.endsWith(".qml") && files.push(path.join(d, e.name)));
walk(dir);
let uses = 0;
for (const f of files.filter(f => path.dirname(f) !== path.join(dir, "components"))) {
    const t = fs.readFileSync(f, "utf8");
    const re = /\b(Toggle|SliderRow|Segmented|Pill|BarCell) \{/g;
    let m;
    while ((m = re.exec(t))) {
        let depth = 0, j = m.index + m[0].length - 1;
        const start = j;
        for (; j < t.length; j++) { if (t[j] === "{") depth++; else if (t[j] === "}" && --depth === 0) break; }
        // The block's own lines only, not a child's.
        let own = "", d = 0;
        for (let k = start + 1; k < j; k++) { if (t[k] === "{") d++; else if (t[k] === "}") d--; else if (d === 0) own += t[k]; }
        uses++;
        const line = t.slice(0, m.index).split("\n").length;
        ok("UI-6: " + path.relative(dir, f) + ":" + line + ": the " + m[1] + " has a label", /(^|[;\n])\s*label: \S/.test(own));
    }
}
ok("UI-6: the controls that need a label were found (" + uses + ")", uses >= 14);
JS
)
check "UI-6: the rail's projects and its Add are named buttons" bash -c 'grep -qxF "                Accessible.name: \"Project \" + modelData.name + (current ? \", current\" : \"\")" "$1" && grep -qxF "            Accessible.name: \"Add a project\"" "$1"' _ "$ROOT/shell/components/RailList.qml"
check "UI-6: the bar's workspace squares are named buttons" grep -qxF '                        Accessible.name: "Workspace " + modelData + (active ? ", current" : "")' "$ROOT/shell/bar/Bar.qml"
check "UI-6: the motion follows SIMURVAN_REDUCED_MOTION (set by the session and the login screen)" grep -qxF '    readonly property bool reducedMotion: Quickshell.env("SIMURVAN_REDUCED_MOTION") === "1"' "$ROOT/shell/services/Theme.qml"

# ADR 0036's test-only switches are decided before any window exists: a
# binding that reads the file while the objects are made (blockLoading,
# text(), then FileView's `loaded`, since the file is empty), never a value
# set in Component.onCompleted, which runs after the Variants made the
# island and the rail (or the greeter's window) and Quickshell still gave
# them windows: the flash the shell-watch E2E case caught (follow-up of
# job 150856639153).
draws_nothing_binding() { # draws_nothing_binding <qml> <file id>
    python3 - "$1" "$2" <<'PY'
import re, sys
q, fid = open(sys.argv[1]).read(), sys.argv[2]
m = re.search(r"readonly property bool drawNothing: \{\n\s*" + fid + r"\.text\(\);\n\s*return " + fid + r"\.loaded;\n\s*\}", q)
assert m, "drawNothing is not a binding on " + fid + ".loaded"
assert not re.search(r"drawNothing\s*=[^=]", q), "drawNothing is assigned"
for block in re.findall(r"Component\.onCompleted:\s*(\{.*?\n\s*\}|[^\n]*)", q, re.S):
    assert fid not in block, "read in Component.onCompleted"
PY
}
check "ADR 0036: the shell's draw-nothing switch is a binding read before the island and the rail are made" draws_nothing_binding "$ROOT/shell/shell.qml" drawNothingFile
check "ADR 0036: the greeter's draw-nothing switch is a binding read before its window is made" draws_nothing_binding "$ROOT/shell/greeter/Greeter.qml" drawNothingFile

# ---- ADR 0211: the Wi-Fi page says how good the connection is in words
Q=$ROOT/shell/services/Quality.js
tally < <(js "$Q" '
const p = (avg_ms, loss, jitter_ms) => ({ avg_ms, loss, jitter_ms });
ok("0211: no ping yet: Checking", verdict(null, 80).word === "Checking");
ok("0211: no reply from the internet: No internet", verdict(p(null, 100, null), 80).level === "bad");
ok("0211: all lost: No internet", verdict(p(20, 100, 1), 80).level === "bad");
ok("0211: quick, steady, strong: Excellent", verdict(p(18, 0, 2), 82).word === "Excellent");
ok("0211: slower: Good", verdict(p(70, 0, 5), 82).word === "Good");
ok("0211: jittery counts", verdict(p(18, 0, 25), 82).word === "Good");
ok("0211: lossy or slow: Unsteady", verdict(p(20, 5, 2), 82).word === "Unsteady" && verdict(p(180, 0, 2), 82).word === "Unsteady");
ok("0211: a weak signal costs one step", verdict(p(18, 0, 2), 20).word === "Good" && verdict(p(70, 0, 5), 20).word === "Unsteady");
ok("0211: never below Unsteady while it answers", verdict(p(180, 4, 50), 10).word === "Unsteady");
ok("0211: every verdict but Checking says what it means", [p(18, 0, 2), p(70, 0, 5), p(180, 0, 2), p(null, 100, null)].every(x => verdict(x, 82).note !== ""));
')
check "ADR 0211: the Wi-Fi page reads the verdict from Quality.js" grep -qF 'Quality.verdict(Net.internetPing' "$ROOT/shell/panels/wifi/WifiPage.qml"

# ---- the Wi-Fi rows: the network in use is one, first under Saved (job b6)
WR=$ROOT/shell/services/WifiRows.js
tally < <(js "$WR" '
const n = (ssid, known, active) => ({ ssid, known, active });
const r = rows([n("Far", false, false), n("Office", true, false), n("Home", true, true), n("Cafe", false, false), n("Lab", true, false)]);
ok("wifi rows: the one in use is a row, the first (1 focuses it, Delete twice forgets it)", r.length === 5 && r[0].ssid === "Home");
ok("wifi rows: then the other saved ones, then the rest, each in its order", r.map(x => x.ssid).join(",") === "Home,Office,Lab,Far,Cafe");
ok("wifi rows: the one in use is in the Saved group even when not marked saved", saved(n("X", false, true)) && !saved(n("Y", false, false)) && rows([n("Y", false, false), n("X", false, true)])[0].ssid === "X");
ok("0279: each row, its fan follows its signal as on the bar", levelOf(90) === 3 && levelOf(67) === 3 && levelOf(66) === 2 && levelOf(34) === 2 && levelOf(33) === 1 && levelOf(0) === 1 && levelOf(undefined) === 1);
ok("wifi rows: no list is no rows", rows(undefined).length === 0 && rows([]).length === 0);
const L = [n("Office", true, false), n("Home", true, true), n("Cafe", false, false)];
const wl = withLive(L, { enabled: true, ssid: "Office", signal: 81 });
ok("0294: the network in use is the live one, with its live signal", wl.filter(x => x.active).map(x => x.ssid).join() === "Office" && wl[0].signal === 81 && !wl[1].active && L[1].active);
const wa = withLive([], { enabled: true, ssid: "Home", signal: 70 });
ok("0294: before the list is read, the live network is a saved row on its own", wa.length === 1 && wa[0].ssid === "Home" && wa[0].active && wa[0].known && wa[0].signal === 70 && rows(wa)[0].ssid === "Home");
ok("0294: Wi-Fi off, no row is in use", withLive(L, { enabled: false, ssid: null, signal: null }).every(x => !x.active));
ok("0294: a live word naming no network never unmarks the list (not read yet is not Not connected)", withLive(L, { enabled: true, ssid: null, signal: null }).map(x => x.active).join() === "false,true,false");
ok("0294: without a Wi-Fi device the list stands", withLive(L, null).map(x => x.active).join() === "false,true,false" && withLive(null, null).length === 0);
const twin = withLive([n("Same", true, false), n("Same", false, false)], { enabled: true, ssid: "Same", signal: 50 });
ok("0294: one row only is in use when two share a name", twin.filter(x => x.active).length === 1);
')
check "wifi rows: the Wi-Fi page lists its rows from WifiRows.js, the Saved heading by saved()" bash -c 'grep -qF "import \"../../services/WifiRows.js\" as WifiRows" "$1" && grep -qF "WifiRows.rows(root.nets)" "$1" && grep -qF "model: root.listed" "$1" && grep -qF "WifiRows.saved(modelData) ? \"Saved\"" "$1" && ! grep -qF "filter(n => !n.active)" "$1"' _ "$ROOT/shell/panels/wifi/WifiPage.qml"
check "wifi rows: the row in use wears a check and still forgets on Delete twice (ADR 0289)" bash -c 'grep -qF "visible: row.net && row.net.active && !row.armed" "$1" && grep -qF "Status.forget(net.ssid)" "$1"' _ "$ROOT/shell/panels/wifi/WifiRow.qml"

# ---- ADR 0212: what the Bluetooth panel says
B=$ROOT/shell/services/Bt.js
tally < <(js "$B" '
ok("0212: kinds from the icon BlueZ gives", kindOf("audio-headset") === "headphones" && kindOf("audio-card") === "speaker" && kindOf("input-mouse") === "mouse" && kindOf("input-keyboard") === "keyboard" && kindOf("phone") === "phone" && kindOf("") === "bluetooth" && kindOf(undefined) === "bluetooth");
ok("0212: a kind has a word", kindWord("phone") === "Phone" && kindWord("bluetooth") === "Device");
ok("0212: an address is not a name", addressLike("5C:1F:8A:22:90:1B") && addressLike("5c-1f-8a-22-90-1b") && !addressLike("MX Keys") && !addressLike(""));
ok("0212: named needs its own name, not an address", named("MX Keys", "MX Keys") && !named("5C:1F:8A:22:90:1B", "") && !named("x", "5C-1F-8A-22-90-1B") && !named("Alias", "  "));
ok("0212: percent is whole and bounded", percent(0.184) === 18 && percent(1.2) === 100 && percent(-1) === 0);
ok("0212: ten cells, any charge lights one", cells(0, 10) === 0 && cells(0.01, 10) === 1 && cells(0.18, 10) === 2 && cells(0.86, 10) === 9 && cells(1, 10) === 10 && cells(0.3, 10) === 3);
ok("0212: low is 20% or under", low(0.2) && low(0.05) && !low(0.21));
ok("0212: the answer", headline(false, 2) === "Bluetooth is off" && headline(true, 0) === "Nothing connected" && headline(true, 3) === "3 connected");
ok("0212: the lowest battery running out comes first", note([{ name: "A", battery: 0.15 }, { name: "B", battery: 0.08 }, { name: "C", battery: 0.9 }], "A").text === "B is at 8%. Charge it soon." && note([{ name: "B", battery: 0.08 }], "").warn);
ok("0212: else where the sound plays", note([{ name: "A", battery: 0.6 }], "A").text === "Sound plays on A" && !note([], "A").warn);
ok("0212: else nothing", note([], "").text === "");
ok("0212: the sink is the device by its address", isSound({ "api.bluez5.address": "aa:00:00:00:00:01" }, "x", "AA:00:00:00:00:01", "x") && !isSound({ "api.bluez5.address": "AA:00:00:00:00:02" }, "Sony", "AA:00:00:00:00:01", "Sony"));
ok("0212: or by its name when the sink has no address", isSound({}, "Sony", "AA", "Sony") && !isSound(null, "Speakers", "AA", "Sony") && !isSound({}, "", "AA", ""));
ok("0212: seconds left count down to 0", secondsLeft(0, 0, 30000) === 30 && secondsLeft(0, 2500, 30000) === 28 && secondsLeft(0, 31000, 30000) === 0);
ok("0212: devices without a name are counted in words", unnamedNote(0) === "" && unnamedNote(1) === "and 1 device without a name" && unnamedNote(3) === "and 3 devices without a name");
ok("0264: the question says who and what", askTitle({ ask: "confirm", name: "Pixel 8" }) === "Pair with Pixel 8?" && askTitle({ ask: "authorize", name: "Pixel 8" }) === "Pixel 8 wants to pair" && askTitle({ show: "passkey", name: "K380" }) === "Type this code on K380" && askTitle({ ask: "pin", name: "" }) === "PIN for A device" && askTitle(null) === "");
ok("0264: the code is checked against the device", askNote({ ask: "confirm", name: "Pixel 8" }) === "Pair only if Pixel 8 shows the same code." && askNote({ show: "pin" }) === "Then press Enter on it.");
ok("0264: the code as a phone shows it", spacedCode("004242") === "004 242" && spacedCode("1234") === "1234" && spacedCode(undefined) === "");
ok("0264: only a PIN or code is typed", asksText({ ask: "pin" }) && asksText({ ask: "passkey" }) && !asksText({ ask: "confirm" }) && !asksText(null));
ok("0264: what is typed is checked", typedOk({ ask: "passkey" }, "012345") && !typedOk({ ask: "passkey" }, "1234567") && !typedOk({ ask: "passkey" }, "12a") && typedOk({ ask: "pin" }, "0000") && !typedOk({ ask: "pin" }, "") && !typedOk({ ask: "pin" }, "12345678901234567"));
')
check "ADR 0212: the Bluetooth page reads its words from Bt.js" grep -qF 'import "../../services/Bt.js" as Bt' "$ROOT/shell/panels/bluetooth/BluetoothPage.qml"

# ---- ADR 0213: what the Sound panel says
S=$ROOT/shell/services/Sound.js
tally < <(js "$S" '
ok("0213: headphones by form factor or name", kindOf({ "device.form_factor": "headphone" }, "X", true) === "headphones" && kindOf({}, "Galaxy Buds", true) === "headphones" && kindOf({ "device.form_factor": "headset" }, "", true) === "headphones");
ok("0213: a display by its bus", kindOf({}, "LG UltraFine HDMI", true) === "display" && kindOf({}, "Dell DisplayPort", true) === "display");
ok("0213: else a speaker; an input is a mic", kindOf({}, "Built-in Audio", true) === "speaker" && kindOf(null, undefined, true) === "speaker" && kindOf({}, "Headset", false) === "mic");
ok("0213: the output is named for what it is", outputTitle("headphones") === "Headphones" && outputTitle("display") === "Display" && outputTitle("speaker") === "Speakers");
ok("0213: icons per kind", iconOf("headphones") === "headphones" && iconOf("speaker") === "volume" && iconOf("mic") === "mic");
ok("0213: PipeWire words taken off a name", shortName("Built-in Audio Analog Stereo") === "Built-in Audio" && shortName("HDA Intel PCH Digital Surround 5.1") === "HDA Intel PCH" && shortName("Sony WH-1000XM5") === "Sony WH-1000XM5" && shortName("") === "Unknown device");
ok("0213: summary says the level and the apps", summary(0.62, false, 2) === "62% · 2 apps playing" && summary(0.5, false, 1) === "50% · 1 app playing" && summary(1, false, 0) === "100% · nothing playing");
ok("0213: muted says how to undo it", summary(0.62, true, 2) === "Muted. M turns it back on.");
ok("0213: who listens, once each", micUsers([]) === "" && micUsers(["", null]) === "" && micUsers(["Zoom", "Zoom"]) === "Microphone in use by Zoom" && micUsers(["Zoom", "Discord"]) === "Microphone in use by Zoom and Discord" && micUsers(["a", "b", "c"]) === "Microphone in use by 3 apps");
ok("0213: peak cells on a decibel scale", peakCells(0, 12) === 0 && peakCells(-1, 12) === 0 && peakCells(1, 12) === 12 && peakCells(2, 12) === 12 && peakCells(0.1, 12) === 7 && peakCells(0.01, 12) === 2 && peakCells(0.001, 12) === 0);
ok("0288: the wave rises and falls with music", waveLevel(0) === 0 && waveLevel(-1) === 0 && waveLevel(1) === 1 && waveLevel(2) === 1 && waveLevel(0.0316) === 0 && Math.abs(waveLevel(0.5) - Math.pow(1 - 6.0206 / 30, 3)) < 1e-3 && waveLevel(0.25) < waveLevel(0.5));
const w0 = pushWave([], 0.5, 4), w1 = pushWave([0.1, 0.2, 0.3, 0.4], 2, 4);
ok("0288: the wave keeps its last n, oldest first", w0.join() === "0,0,0,0.5" && w1.join() === "0.2,0.3,0.4,1" && pushWave(null, -1, 2).join() === "0,0");
ok("0293: an app is the name a person sees, else its program", appKey({ "application.process.binary": "chromium", "application.name": "Chromium" }) === "chromium" && appKey({ "application.process.binary": "pacat", "application.name": "Spotify" }) === appKey({ "application.process.binary": "spotify", "application.name": "Spotify" }) && appKey({ "application.process.binary": "mpv" }) === "mpv" && appKey({}, "node.x") === "node.x" && appKey(null, "") === "");
const ga = groupApps([
  { key: "chromium", name: "Chromium", icon: "", media: "YouTube", muted: false },
  { key: "spotify", name: "Spotify", icon: "spotify", media: "Bahar", muted: true },
  { key: "chromium", name: "Chromium", icon: "chromium", media: "Meet", muted: false },
  { key: "chromium", name: "Chromium", icon: "", media: "YouTube", muted: true },
  { key: "mpv", name: "mpv", icon: "", media: "", muted: false }]);
ok("0293: two Chromium tabs are one Chromium", ga.length === 3 && ga[0].key === "chromium" && ga[0].members.join() === "0,2,3" && ga[0].medias.join() === "YouTube,Meet" && ga[0].icon === "chromium" && !ga[0].muted);
ok("0293: apps that sound first, the muted after", ga.map(g => g.key).join() === "chromium,mpv,spotify" && ga[2].muted && groupApps([]).length === 0 && groupApps(null).length === 0);
const odd = groupApps([{ key: "constructor", name: "Constructor", muted: false }, { key: "__proto__", name: "Proto", muted: false }, { key: "constructor", name: "Constructor", media: "x", muted: false }, { key: "tostring", name: "toString", muted: true }]);
ok("0293 (#347 review): names like constructor and __proto__ group like any other", odd.length === 3 && odd[0].key === "constructor" && odd[0].members.join() === "0,2" && odd[1].key === "__proto__" && odd[1].members.join() === "1" && odd[2].key === "tostring");
ok("0293: the microphone test says what it hears", micVerdict([], false) === "Say something" && micVerdict([0.001, 0.005], false) === "Say something" && micVerdict([0.002, 0.2, 0.05], false) === "Sounds good" && micVerdict([0.3, 0.95], false) === "Too loud" && micVerdict([0.5], true) === "Microphone is muted" && micVerdict(null, false) === "Say something");
ok("0293 (#347 review): what plays, read live, once each", uniqueTexts(["YouTube", "", null, undefined, " Meet ", "YouTube"]).join() === "YouTube,Meet" && uniqueTexts(null).length === 0);
ok("0293: what plays, once, and how many more", appDetail(["YouTube", "Meet"]) === "YouTube +1" && appDetail(["Bahar"]) === "Bahar" && appDetail([]) === "" && appDetail(null) === "");
ok("0293: the level of an app is its loudest stream", groupLevel([0.4, 1.2, 0.9]) === 1.2 && groupLevel([]) === 0);
ok("0293: the glow rises at once, falls softly, and only shows the level with reduced motion", pulseStep(0.2, 0.7, false) === 0.7 && Math.abs(pulseStep(1, 0, false) - 0.82) < 1e-9 && pulseStep(0.01, 0, false) === 0 && pulseStep(1, 0.3, true) === 0.3 && pulseStep(0, 3, false) === 1);
')
check "ADR 0213: the Sound page reads its words from Sound.js" grep -qF 'import "../../services/Sound.js" as Sound' "$ROOT/shell/panels/sound/SoundPage.qml"

# ---- ADR 0214: what the Display panel says
D=$ROOT/shell/services/Display.js
tally < <(js "$D" '
ok("0214: screen names", screenTitle({ internal: true, title: "BOE" }) === "Built-in screen" && screenTitle({ internal: false, title: "Dell U2723QE" }) === "Dell U2723QE" && screenTitle({ name: "DP-2", title: "" }) === "DP-2" && screenTitle(null) === "");
ok("0214: short words", screenWord({ internal: true }) === "Built-in" && screenWord({ title: " LG " }) === "LG");
ok("0214: scale as written", scaleText(120) === "1×" && scaleText(150) === "1.25×" && scaleText(160) === "1.33×" && scaleText(240) === "2×");
ok("0214: space at a scale, turned", space(2880, 1920, 240, 0) === "1440 × 960" && space(2880, 1920, 240, 1) === "960 × 1440");
ok("0214: rate in a word", rateWord(120) === "smooth" && rateWord(75) === "smoother" && rateWord(60) === "standard");
ok("0214: summary", summary(2880, 1920, 120, 240, 0) === "2880 × 1920 at 120 Hz · text 2×, space of 1440 × 960");
ok("0214: rotation names", turnShort(0) === "Normal" && turnShort(1) === "Right" && turnShort(2) === "Flipped" && turnShort(3) === "Left" && turnShort(5) === "Right");
ok("0214: a change said as from and to", changeLine(120, 60, "2880x1920", "2880x1920", 240, 240, 0, 0) === "120 Hz to 60 Hz" && changeLine(60, 60, "2880x1920", "1920x1280", 240, 160, 0, 1) === "2880 × 1920 to 1920 × 1280, text 2× to 1.33×, Normal to Right" && changeLine(60, 60, "a", "a", 120, 120, 0, 0) === "");
')
tally < <(js "$D" '
const lap = { name: "eDP-1", enabled: true, mirror: "", w: 2880, h: 1800, refresh: 120, step: 240, turn: 0, x: 0, y: 0, vrr: 0 };
const dell = { name: "DP-1", enabled: true, mirror: "", w: 3840, h: 2160, refresh: 60, step: 180, turn: 0, x: 1440, y: 0, vrr: 1 };
const tv = { name: "HDMI-A-1", enabled: true, mirror: "", w: 1920, h: 1080, refresh: 60, step: 120, turn: 0, x: 4000, y: 0, vrr: 0 };
const ok3 = (ds) => { const s = ds.filter(shows); return s.every((a, i) => s.every((b, j) => i === j || !overlaps(rectOf(a), rectOf(b)))) && s.every(a => s.length === 1 || s.some(b => b !== a && touches(rectOf(a), rectOf(b)))); };
ok("0254: logical size is the mode over the scale, turned", logical(lap).w === 1440 && logical(lap).h === 900 && logical(Object.assign({}, tv, { turn: 1 })).w === 1080);
ok("0254: a drop lands beside another screen, edge to edge", JSON.stringify(snap([lap, dell], 1, -2600, 10)) === JSON.stringify({ x: -2560, y: 0 }));
ok("0254: alone, a screen sits at the start", JSON.stringify(snap([lap], 0, 500, 500)) === JSON.stringify({ x: 0, y: 0 }));
ok("0254: Shift+Down puts a screen under its neighbour", JSON.stringify(nudge([lap, dell], 1, "down")) === JSON.stringify({ x: 0, y: 900 }));
ok("0254: nothing further that way: null", nudge([lap, dell], 1, "right") === null);
const grown = settle([Object.assign({}, lap, { step: 120 }), dell, tv], 0, [lap, dell, tv]);
ok("0254: a larger screen pushes its neighbours along and nothing overlaps", ok3(grown) && grown[1].x === 2880 && grown[2].x === 5440 && grown[1].y === 0 && grown[2].y === 0);
const moved = settle([Object.assign({}, lap, { x: -5000 }), dell, tv], 0);
ok("0254: settle starts the layout at 0,0", Math.min.apply(null, moved.map(d => d.x)) === 0 && ok3(moved));
const sa = Object.assign({}, tv, { name: "A", x: 0 }), sb = Object.assign({}, tv, { name: "B", x: 1920 }), sc = Object.assign({}, tv, { name: "C", x: 3840 });
const dropped = settle([sa, Object.assign({}, sb, { x: 5760 }), sc], 1, [sa, sb, sc]);
ok("0254: a screen dragged past its neighbours lands where it was dropped", ok3(dropped) && dropped[0].x === 0 && dropped[2].x === 1920 && dropped[1].x === 3840 && dropped.every(d => d.y === 0));
const lifted = settle([sa, Object.assign({}, sb, { x: 0, y: -1080 }), sc], 1, [sa, sb, sc]);
ok("0254: a screen dragged on top of another stays there, the rest close up in order", ok3(lifted) && lifted[1].x === 0 && lifted[1].y === 0 && lifted[0].x === 0 && lifted[0].y === 1080 && lifted[2].x === 1920 && lifted[2].y === 1080);
const off = settle([lap, Object.assign({}, dell, { enabled: false }), tv]);
ok("0254: a screen turned off leaves no gap", ok3(off) && off[2].x === 1440);
ok("0254: a copy takes no place", box([lap, Object.assign({}, dell, { mirror: "eDP-1" })]).w === 1440);
ok("0254: numbers left to right, then the rest", JSON.stringify(numbers([tv, lap, Object.assign({}, dell, { enabled: false })])) === JSON.stringify({ "eDP-1": 1, "HDMI-A-1": 2, "DP-1": 3 }));
const s1 = { name: "DP-1", disabled: false, mirror: "", width: 3840, height: 2160, refresh: 60, scale: 180, transform: 0, x: 1440, y: 0, vrr: 1, vrr_capable: true, main: true };
const s0 = { name: "eDP-1", internal: true, disabled: false, mirror: "", width: 2880, height: 1800, refresh: 120, scale: 240, transform: 0, x: 0, y: 0, vrr: 0, vrr_capable: false, main: false };
ok("0254: an unchanged layout is no change", !differs(s1, draftOf(s1)) && layoutJson([s0, s1], [draftOf(s0), draftOf(s1)], "DP-1") === "{\"screens\":[]}");
const j = JSON.parse(layoutJson([s0, s1], [draftOf(s0), Object.assign(draftOf(s1), { vrr: 2, turn: 1 })], "eDP-1"));
ok("0254: the try names only what changes, with the main screen", j.screens.length === 1 && j.screens[0].output === "DP-1" && j.screens[0].mode === "3840x2160@60" && j.screens[0].scale === 1.5 && j.screens[0].vrr === 2 && j.screens[0].transform === 1 && j.main === "eDP-1");
ok("0254: no vrr sent for a screen that takes none", !("vrr" in JSON.parse(layoutJson([s0], [Object.assign(draftOf(s0), { step: 120 })], "")).screens[0]));
ok("0254: states in a few words", stateLine(s0, Object.assign(draftOf(s0), { enabled: false }), [s0, s1], [draftOf(s0), draftOf(s1)]) === "Off" && stateLine(Object.assign({}, s0, { disabled: true }), Object.assign(draftOf(s0), { enabled: false }), [s0, s1], [draftOf(s0), draftOf(s1)]) === "Off while the lid is closed" && stateLine(s0, Object.assign(draftOf(s0), { mirror: "DP-1" }), [s0, Object.assign({}, s1, { title: "Dell" })], [draftOf(s0), draftOf(s1)]) === "Copy of Dell");
ok("0254: a change across screens said once", pendingLine([s0, s1], [Object.assign(draftOf(s0), { refresh: 60 }), Object.assign(draftOf(s1), { step: 120 })], "DP-1", 0) === "120 Hz to 60 Hz, 1 other screen changes" && pendingLine([s0, s1], [draftOf(s0), draftOf(s1)], "eDP-1", 1) === "Built-in becomes the main screen");
ok("0254: variable refresh in words", vrrWord(0) === "Off" && vrrWord(1) === "On" && vrrWord(2) === "Full screen only");
const pa = { parent: null }, pb = { parent: pa }, pc = { parent: pb };
ok("0287 (#341 review): an item is inside its container, or is it", isInside(pc, pa) && isInside(pa, pa) && !isInside(pa, pc) && !isInside(null, pa));
ok("0287: text sizes in whole and quarter steps, and the one in use", niceScales([120, 150, 160, 180, 192, 200, 240, 288], [192]).join() === "120,150,180,192,240" && niceScales([120, 160], [160]).join() === "120,160" && niceScales(null, []).length === 0);
')
tally < <(js "$D" '
const modes = [
  { width: 2560, height: 1440, refresh: 59.951, scales: [120, 150, 180] },
  { width: 1920, height: 1080, refresh: 60, scales: [120, 150] },
  { width: 2560, height: 1440, refresh: 165.08, scales: [120, 150, 180] },
  { width: 2560, height: 1440, refresh: 120, scales: [120, 150, 180] },
  { width: 2560, height: 1440, refresh: 60, scales: [120, 150, 180] },
  { width: 2560, height: 1440, refresh: 100, scales: [120, 150, 180] },
  { width: 1920, height: 1200, refresh: 60, scales: [120] },
  { width: 2560, height: 1080, refresh: 60, scales: [120] },
  { width: 1600, height: 900, refresh: 60, scales: [120] },
  { width: 1280, height: 720, refresh: 60, scales: [120] },
  { width: 1024, height: 576, refresh: 60, scales: [120] },
  { width: 1920, height: 1080, refresh: 120, scales: [120, 150] }];
ok("0337: sizes by the names people use", sizeName(3840, 2160) === "4K" && sizeName(5120, 2880) === "5K" && sizeName(2560, 1440) === "1440p" && sizeName(1920, 1080) === "1080p" && sizeName(2880, 1800) === "1800p");
const z = sizesOf(modes, [2560, 1440]);
ok("0337: the native size and smaller ones of its shape, largest first, at most four", z.map(x => x.label).join() === "1440p,1080p,900p,720p" && z[0].native && z[0].key === "2560x1440" && z[1].key === "1920x1080" && !z[1].native);
ok("0337: another shape (1920 × 1200, an ultrawide) is not offered beside a 16:9 screen", !z.some(x => x.key === "1920x1200" || x.key === "2560x1080"));
const u = sizesOf(modes, null);
ok("0337: no native known: every shape, each name once (the largest keeps it), at most four", u.length === 4 && u[0].key === "2560x1440" && u.filter(x => x.label === "1080p").length === 1 && u.find(x => x.label === "1080p").key === "2560x1080" && sizesOf(null, null).length === 0);
ok("0337: a size'"'"'s rates, fastest first, one per whole Hz, at most three", ratesOf(modes, "2560x1440").join() === "165.08,120,100" && ratesOf(modes, "1920x1080").join() === "120,60" && ratesOf(modes, "800x600").length === 0);
ok("0337: 59.95 and 60 are one rate, the faster kept", ratesOf([{ width: 1, height: 1, refresh: 59.951 }, { width: 1, height: 1, refresh: 60 }], "1x1").join() === "60");
ok("0337: rates in words, whole", rateLabel(144) === "144 Hz" && rateLabel(59.951) === "60 Hz" && rateLabel(165.08) === "165 Hz");
let m = modeFor(modes, "2560x1440", 0, 150);
ok("0337: a size at its fastest rate keeps a sharp text size", m.width === 2560 && m.refresh === 165.08 && m.step === 150);
m = modeFor(modes, "1920x1200", 0, 180);
ok("0337: a size that cannot show the text size sharp takes the nearest it can", m.width === 1920 && m.height === 1200 && m.step === 120);
m = modeFor(modes, "1920x1080", 60, 150);
ok("0337: a rate picks that mode", m.refresh === 60 && m.step === 150);
const close = [{ width: 1, height: 1, refresh: 59.951, scales: [120] }, { width: 1, height: 1, refresh: 59.94, scales: [120] }];
ok("0337 (review on #396): a rate names its mode exactly, never a near one", modeFor(close, "1x1", 59.95, 120).refresh === 59.951 && modeFor(close, "1x1", 59.94, 120).refresh === 59.94);
ok("0337: a rate or a size the screen lacks: nothing", modeFor(modes, "1920x1080", 75, 120) === null && modeFor(modes, "800x600", 0, 120) === null);
const sc = { inches: 27 };
ok("0337: the card line: size by name, rate, diagonal as it will be; off, or a copy", cardLine(sc, { w: 2560, h: 1440, refresh: 120, enabled: true, mirror: "" }) === "1440p · 120 Hz · 27 in" && cardLine({}, { w: 1920, h: 1080, refresh: 59.951, enabled: true, mirror: "" }) === "1080p · 60 Hz" && cardLine(sc, { w: 1, h: 1, refresh: 60, enabled: false, mirror: "" }) === "Off" && cardLine(sc, { w: 1, h: 1, refresh: 60, enabled: true, mirror: "eDP-1" }) === "Showing a copy" && cardLine(null, null) === "");
')
# ---- ADR 0317: an external screen's own brightness, paced
L=$ROOT/shell/services/ScreenLight.js
tally < <(js "$L" '
ok("0317: asked only for an external screen that is on", asks({ name: "DP-1" }) && !asks({ name: "eDP-1", internal: true }) && !asks({ name: "DP-1", disabled: true }) && !asks(null) && !asks({ name: "" }));
ok("0317: the level only for the screen asked, as a whole percent", levelOf("{\"output\":\"DP-1\",\"percent\":64,\"current\":64,\"max\":100}\n", "DP-1") === 64 && levelOf("{\"output\":\"DP-2\",\"percent\":64}", "DP-1") === null && levelOf("{\"output\":\"DP-1\",\"percent\":101}", "DP-1") === null && levelOf("{\"output\":\"DP-1\",\"percent\":6.5}", "DP-1") === null && levelOf("VCP 10 ERR", "DP-1") === null && levelOf("", "DP-1") === null);
ok("0317: exit 2 is unsupported, another failure says nothing", readResult(2, "", "DP-1").kind === "unsupported" && readResult(1, "", "DP-1").kind === "none" && readResult(0, "{\"output\":\"DP-1\",\"percent\":5}", "DP-1").percent === 5 && readResult(0, "junk", "DP-1").kind === "none");
let r = plan(fresh(), { t: "move", name: "DP-1", percent: 40, now: 1000 });
ok("0317: the first move writes at once", r.start && r.start.name === "DP-1" && r.start.percent === 40 && r.wait === 0);
r = plan(r.st, { t: "move", name: "DP-1", percent: 45, now: 1050 });
ok("0317: no second write while one runs", r.start === null);
r = plan(r.st, { t: "move", name: "DP-1", percent: 52.4, now: 1080 });
r = plan(r.st, { t: "done", now: 1100 });
ok("0317: after a write, the next waits out the gap", r.start === null && r.wait === 100);
r = plan(r.st, { t: "tick", now: 1200 });
ok("0317: then only the last value is written", r.start && r.start.percent === 52 && r.st.wants.length === 0);
r = plan(r.st, { t: "done", now: 1230 });
ok("0317: nothing more to write once the hand stopped", r.start === null && r.wait === 0 && r.st.running === null);
let q = fresh(), n = 0;
for (let t = 0; t < 1000; t += 10) { const x = plan(q, { t: "move", name: "DP-1", percent: t / 10, now: t }); q = x.st; if (x.start) { n++; q = plan(q, { t: "done", now: t + 5 }).st; } }
ok("0317: a second of dragging is at most 5 writes", n <= 5 && n >= 4);
ok("0317: a move past the ends is held to 0..100", plan(fresh(), { t: "move", name: "DP-1", percent: 140, now: 0 }).start.percent === 100 && plan(fresh(), { t: "move", name: "DP-1", percent: -3, now: 0 }).start.percent === 0);
let m = plan(fresh(), { t: "move", name: "DP-1", percent: 10, now: 0 });
m = plan(m.st, { t: "move", name: "DP-1", percent: 30, now: 50 });
m = plan(m.st, { t: "move", name: "HDMI-A-1", percent: 80, now: 60 });
m = plan(m.st, { t: "done", now: 300 });
const first = m.start;
m = plan(m.st, { t: "done", now: 600 });
ok("0317 (Greptile on #374): a move on another screen never takes one screen\x27s last value away", first && first.name === "DP-1" && first.percent === 30 && m.start && m.start.name === "HDMI-A-1" && m.start.percent === 80 && m.st.wants.length === 0);
const busy = plan(fresh(), { t: "move", name: "DP-1", percent: 40, now: 0 }).st;
ok("0317: a read is shown only while nothing for that screen waits or is written", !takesRead(busy, "DP-1") && takesRead(busy, "HDMI-A-1") && takesRead(fresh(), "DP-1"));
')
check "ADR 0317: the Display page paces its writes with ScreenLight.js" grep -qF 'import "../../services/ScreenLight.js" as ScreenLight' "$ROOT/shell/panels/display/DisplayPage.qml"

# ---- ADR 0323: an administrator's password, asked for by the shell
K=$ROOT/shell/services/PolkitAsk.js
tally < <(js "$K" '
ok("0323: the polkit message as the thing done", what("Authentication is required to update the system.") === "Update the system" && what("Authentication is needed for running a program as another user") === "Running a program as another user");
ok("0323: another message kept, trimmed", what("  Manage   the drives! ") === "Manage the drives" && what("") === "Make a change to the system" && what(null) === "Make a change to the system");
ok("0323: who answers by the name they go by, else the account", who({ displayName: "Saman Shirdel", string: "saman" }) === "Saman Shirdel" && who({ displayName: " ", string: "saman" }) === "saman" && who(null) === "");
ok("0323: a wrong password said plainly; else what PAM said", note(true, "", false) === "That password did not work. Try again." && note(false, "Place your finger on the reader", false) === "Place your finger on the reader" && note(false, "", false) === "");
ok("0327 (Greptile on #384): PAM refused (a locked account): its words, never an old wrong password", note(true, "The account is locked due to 3 failed logins.", true, true) === "The account is locked due to 3 failed logins." && note(true, "", false, true) === "This account cannot allow changes right now." && note(true, "", false, false) === "That password did not work. Try again.");
')
P=$ROOT/shell/bar/PolkitAsk.qml
check "ADR 0323: the shell is the polkit agent, its card on every screen" bash -c 'grep -qF "sourceComponent: PolkitAgent {}" "$1" && grep -qF "flow: polkit.item ? polkit.item.flow : null" "$1"' _ "$ROOT/shell/shell.qml"
check "ADR 0323: hyprpolkitagent only when the shell is not the agent" bash -c 'grep -qF "if (!polkit.item || !polkit.item.isRegistered)" "$1" && grep -qF "\"start\", \"hyprpolkitagent\"]" "$1" && ! grep -q "start hyprpolkitagent" "$2"' _ "$ROOT/shell/shell.qml" "$ROOT/system/usr/share/simurvan/hypr/autostart.lua"
# Greptile on #380: nothing of one request reaches the next; the field has
# the keyboard whenever a password is asked for.
check "ADR 0323 (Greptile on #380): a new or closed request empties the field and hides it again" bash -c 'grep -qF "onFlowChanged: win.fresh()" "$1" && grep -qF "onAskingChanged: win.fresh()" "$1" && grep -qF "pass.reveal = false" "$1"' _ "$P"
check "ADR 0323 (Greptile on #380): the field takes the keyboard when a password is asked for, and again after a wrong one" bash -c 'grep -qF "function fresh()" "$1" && grep -qF "function onFailedChanged()" "$1" && grep -qF "function onIsResponseRequiredChanged()" "$1" && [ "$(grep -c "pass.input.forceActiveFocus()" "$1")" -ge 2 ]' _ "$P"
# Greptile on #380: a shell that runs but draws nothing is told by its
# watchdog to give up being the agent, and hyprpolkitagent asks instead.
check "ADR 0323 (Greptile on #380): the shell gives up being the agent when told (polkitAway)" bash -c 'grep -qF "active: shellRoot.polkitHere" "$1" && grep -qF "function polkitAway(): void" "$1" && grep -qF "shellRoot.polkitHere = false;" "$1"' _ "$ROOT/shell/shell.qml"
check "ADR 0323 (Graphite on #380): the shell becomes the agent again when asked (polkitBack)" bash -c 'grep -qF "function polkitBack(): void" "$1" && grep -qF "Qt.callLater(() => shellRoot.polkitHere = true)" "$1"' _ "$ROOT/shell/shell.qml"
check "ADR 0323: the card takes the keyboard while it asks, and only then" grep -qF 'WlrLayershell.keyboardFocus: asking ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None' "$P"
check "ADR 0323: Enter allows, Esc cancels, the field empties on each" bash -c 'grep -qF "onAccepted: win.allow()" "$1" && grep -qF "Keys.onEscapePressed: win.cancel()" "$1" && [ "$(grep -c "pass.text = \"\"" "$1")" -ge 2 ] && grep -qF "win.flow.submit(p)" "$1" && grep -qF "cancelAuthenticationRequest()" "$1"' _ "$P"
# Saman (2026-12-25 16:54): the person glyph beside the name, always; no
# picture, no letter.
check "ADR 0323: the person glyph beside the name, never a picture or a letter" bash -c 'grep -qF "name: \"user\"" "$1" && ! grep -qE "pictures\(|Image \{|initial\(" "$1" && ! grep -q "function pictures" "$2"' _ "$P" "$K"
check "ADR 0323: the person glyph is drawn" grep -q '"user": "M' "$ROOT/shell/components/Icons.js"

# ---- ADR 0327: a fingerprint beside the password on the polkit card
tally < <(js "$K" '
const r = (a, m, e, st) => JSON.stringify(reader(a, m, e, st));
const is = (got, glyph, wrong, words) => got === JSON.stringify({ glyph: glyph, wrong: wrong, words: words });
ok("0327: no reader: nothing of it", is(r(false, "", false, false), false, false, "") && is(r(false, "Place your finger on the fingerprint reader", false, false), false, false, ""));
ok("0327: waiting for a finger (pam_fprintd, any finger, any reader): the glyph, and either works", is(r(true, "Place your right index finger on the fingerprint reader", false, false), true, false, "Type your password, or touch the reader") && is(r(true, "Place your finger on Goodix MOC Fingerprint Sensor", false, false), true, false, "Type your password, or touch the reader"));
ok("0327: a swipe reader asks for a swipe", is(r(true, "Swipe your left thumb across the fingerprint reader", false, false), true, false, "Type your password, or swipe your finger across the reader"));
ok("0327: a finger not known: the danger colour, and either still works", is(r(true, "Failed to match fingerprint", true, false), true, true, "Not recognised. Touch the reader again, or type your password"));
ok("0327: a poor read, too quick, off centre, lift: ours, never a danger", is(r(true, "Place your finger on the reader again", false, false), true, false, "Touch the reader again, or type your password") && is(r(true, "Swipe was too short, try again", false, false), true, false, "Too quick. Touch the reader again, or type your password") && is(r(true, "Finger scan was too fast, try again", false, false), true, false, "Too quick. Touch the reader again, or type your password") && is(r(true, "Your finger was not centered, try touching the sensor again", false, false), true, false, "Place your finger in the middle of the reader, or type your password") && is(r(true, "Remove your finger, and try touching the sensor again", false, false), true, false, "Lift your finger, then touch the reader again, or type your password"));
ok("0327: the reader stopped: no glyph, the password only", is(r(false, "Failed to match fingerprint", true, true), false, false, "The reader stopped. Type your password"));
ok("0327: words of a reader we do not know: the glyph, as they are, an error in the danger colour", is(r(true, "An unknown error occurred", true, false), true, true, "An unknown error occurred") && is(r(true, "Something new", false, false), true, false, "Something new"));
')
check "ADR 0327: the card reads the flow's reader (Quickshell's AuthFlow, side-by-side.patch)" grep -qF 'PolkitAsk.reader(!!flow.readerActive, flow.readerMessage, !!flow.readerIsError, !!flow.readerStopped)' "$P"
check "ADR 0327: the password field is always there, never swapped for the reader" bash -c '! grep -qE "visible: !win\.reader|visible: win\.reader\.on" "$1" && grep -qF "visible: win.reader.glyph" "$1"' _ "$P"
check "ADR 0327: the glyph breathes only while it waits, and never with reduced motion" grep -qF 'running: win.reader.glyph && !win.reader.wrong && !Theme.reducedMotion' "$P"
check "ADR 0327: a finger not known holds the danger colour two seconds (pam_fprintd asks again at once)" bash -c 'grep -qF "interval: 2000" "$1" && grep -qF "readonly property var reader: hold.running && readerNow.glyph && readerHeld ? readerHeld : readerNow" "$1" && grep -qF "hold.stop();" "$1"' _ "$P"
check "ADR 0327 (Greptile on #384): typed text stops short of the reader and the layout (Field.endInset)" bash -c 'grep -qF "anchors.rightMargin: 8 + root.endInset" "$1" && grep -qF "endInset: fieldEnd.width + 8" "$2" && grep -qF "id: fieldEnd" "$2" && [ "$(sed -n "/id: fieldEnd/,/^                    }/p" "$2" | grep -cE "name: \"fingerprint\"|Keyboard.currentShort")" = 2 ]' _ "$ROOT/shell/components/Field.qml" "$P"
check "ADR 0327 (Greptile on #384): a refused request shows PAM's words, the reader's line gives way, and Allow is off" bash -c 'grep -qF "win.flow.supplementaryIsError, !!win.flow.isRefused)" "$1" && grep -qF "!(win.flow && win.flow.isRefused) && (win.reader.wrong" "$1" && grep -qF "enabled: !(win.flow && win.flow.isRefused)" "$1"' _ "$P"
check "ADR 0327: a finger not known turns the field's edge the danger colour" grep -qF 'border.color: win.reader.wrong ? Theme.danger : pass.input.activeFocus ? Theme.accent : Theme.border' "$P"

# ---- ADR 0322: the chosen screen's facts on the map card
tally < <(js "$D" '
const dell = { width: 3840, height: 2160, refresh: 59.997, inches: 27, ppi: 163.35 };
ok("0322: resolution, size, density and refresh", JSON.stringify(facts(dell)) === JSON.stringify({ res: "3840 × 2160", inches: "27", ppi: "163", hz: "60" }));
ok("0322: a size to a tenth, whole sizes whole", inchText(15.6) === "15.6" && inchText(27.0) === "27" && inchText(13.96) === "14");
ok("0322: no size from the EDID: neither size nor density", facts({ width: 1920, height: 1080, refresh: 60, inches: null, ppi: null }).inches === "" && facts({ width: 1920, height: 1080, refresh: 60, inches: null, ppi: null }).ppi === "" && facts({ width: 1920, height: 1080, refresh: 60, inches: 24, ppi: null }).inches === "");
ok("0322: a high refresh as whole Hz, none unknown", facts({ width: 2560, height: 1440, refresh: 143.97 }).hz === "144" && facts({ width: 2560, height: 1440, refresh: 0 }).hz === "");
ok("0322: nothing without a screen or a mode", facts(null) === null && facts({ width: 0, height: 0 }) === null);
')
check "ADR 0322: the facts sit at the bottom of the map card, from Display.facts of the chosen screen" grep -qF 'readonly property var facts: Display.facts(root.cur)' "$ROOT/shell/panels/display/DisplayPage.qml"
check "ADR 0322: the tiles keep their room above the facts" grep -qF 'readonly property real desk: stage.height - (factsRow.visible ? factsRow.height : 0)' "$ROOT/shell/panels/display/DisplayPage.qml"
# Saman (2026-12-25): the facts are read, never pointed at: no hover, no
# tip, no pointer of their own.
# Saman (2026-12-25 15:44): every figure in one colour, the density too.
check "ADR 0322: the facts' figures are all one colour (no accent in the row)" bash -c 'f=$1; b=$(sed -n "/id: factsRow/,/end of factsRow/p" "$f"); [ -n "$b" ] && ! grep -q "Theme.accent" <<<"$b"' _ "$ROOT/shell/panels/display/DisplayPage.qml"
check "ADR 0322: the facts row takes no pointer (no MouseArea, HoverHandler or tip in it)" bash -c 'f=$1; b=$(sed -n "/id: factsRow/,/end of factsRow/p" "$f"); [ -n "$b" ] && ! grep -qE "MouseArea|HoverHandler|ToolTip|Tip \{|cursorShape|hoverEnabled" <<<"$b"' _ "$ROOT/shell/panels/display/DisplayPage.qml"

# ---- ADR 0318: what a locked drive's card says
A=$ROOT/shell/services/DriveAsk.js
tally < <(js "$A" '
ok("0318: the drive by its name, else its label, else its device", title({ name: "SanDisk Ultra", label: "X", device: "/dev/sdc1" }) === "SanDisk Ultra" && title({ name: " ", label: "BACKUP", device: "/dev/sdd1" }) === "BACKUP" && title({ name: "", label: "", device: "/dev/sdc1" }) === "sdc1" && title(null) === "");
ok("0318: sizes as the box says them, in powers of 1000", sizeText(30752000000) === "31 GB" && sizeText(2000398934016) === "2 TB" && sizeText(1500000000000) === "1.5 TB" && sizeText(7800000000) === "7.8 GB" && sizeText(512000000) === "512 MB" && sizeText(0) === "" && sizeText(-1) === "" && sizeText(undefined) === "");
ok("0318: the first line is the name and the size, or the name alone", line({ name: "SanDisk Ultra", size: 30752000000 }) === "SanDisk Ultra · 31 GB" && line({ name: "SanDisk Ultra", size: 0 }) === "SanDisk Ultra");
ok("0318: a refused passphrase is said so", note({ again: true }) === "That passphrase did not open it. Try again." && note({ again: false }).indexOf("encrypted") >= 0 && note(null).indexOf("encrypted") >= 0);
ok("0318: the rest waiting, in words", more(1) === "" && more(2) === "1 more drive is waiting" && more(4) === "3 more drives are waiting" && more(0) === "");
// Review on #377: two drives that read the same are told apart.
const s1 = { id: 1, name: "SanDisk Ultra", label: "", device: "/dev/sdc1", size: 30752000000 };
const s2 = { id: 2, name: "SanDisk Ultra", label: "WORK", device: "/dev/sdd1", size: 30752000000 };
const s3 = { id: 3, name: "Kingston", device: "/dev/sde1", size: 64000000000 };
ok("0318 (review on #377): alone, the name and size only", line(s1, [s1, s3]) === "SanDisk Ultra · 31 GB" && line(s1) === "SanDisk Ultra · 31 GB");
ok("0318 (review on #377): two alike, each with its label and device", line(s1, [s1, s2]) === "SanDisk Ultra · 31 GB · sdc1" && line(s2, [s1, s2]) === "SanDisk Ultra · 31 GB · WORK · sdd1");
ok("0318 (review on #377): a press answers the question it began on, a key the one shown", target(4, { id: 4 }) === 4 && target(4, { id: 5 }) === -1 && target(-1, { id: 5 }) === 5 && target(-1, null) === -1 && target(4, null) === -1);
// Greptile on #377: the card sits beside the bar on every edge, at its
// middle, a gap clear of it; on no edge it lies under the bar.
const at = (e) => JSON.stringify(place(e, 34, 12));
ok("0318 (Greptile on #377): a top bar: the card under it, centred across", at("top") === JSON.stringify({ top: true, bottom: false, left: false, right: false, mTop: 46, mBottom: 0, mLeft: 0, mRight: 0 }));
ok("0318 (Greptile on #377): a bottom bar: the card over it", at("bottom") === JSON.stringify({ top: false, bottom: true, left: false, right: false, mTop: 0, mBottom: 46, mLeft: 0, mRight: 0 }));
ok("0318 (Greptile on #377): a left bar: the card beside it, centred down", at("left") === JSON.stringify({ top: false, bottom: false, left: true, right: false, mTop: 0, mBottom: 0, mLeft: 46, mRight: 0 }));
ok("0318 (Greptile on #377): a right bar: the card beside it", at("right") === JSON.stringify({ top: false, bottom: false, left: false, right: true, mTop: 0, mBottom: 0, mLeft: 0, mRight: 46 }));
ok("0318 (Greptile on #377): an edge not known reads as the top", at("") === at("top") && at(undefined) === at("top"));
')
check "ADR 0318: the card reads its words from DriveAsk.js" grep -qF 'import "../services/DriveAsk.js" as DriveAsk' "$ROOT/shell/bar/DriveAsk.qml"
check "ADR 0318 (review on #377): the buttons answer the question their press began on, the first line tells drives apart" bash -c 'f=$1; grep -qF "DriveAsk.target(held, win.ask)" "$f" && grep -qF "onPressed: win.held = win.ask ? win.ask.id : -1" "$f" && grep -qF "DriveAsk.line(win.ask, Drives.asks)" "$f"' _ "$ROOT/shell/bar/DriveAsk.qml"
# Greptile on #377: a key never answers with a pointer's press; only a
# click by the pointer carries the question its press began on.
check "ADR 0318 (Greptile on #377): keys answer the question shown, a pointer's click the one it pressed on" bash -c 'f=$1; [ "$(grep -cF "win.unlock(-1)" "$f")" -ge 1 ] && [ "$(grep -cF "win.leave(-1)" "$f")" -ge 2 ] && grep -qF "onClicked: pointer => win.unlock(pointer ? win.held : -1)" "$f" && grep -qF "onClicked: pointer => win.leave(pointer ? win.held : -1)" "$f" && ! grep -qE "win\.(unlock|leave)\(\)" "$f"' _ "$ROOT/shell/bar/DriveAsk.qml"
check "the Button says when it is pressed, and whether a click came from the pointer" bash -c 'f=$1; grep -qF "onPressed: root.pressed()" "$f" && grep -qF "signal clicked(bool pointer)" "$f" && grep -qF "root.clicked(true)" "$f" && [ "$(grep -cF "root.clicked(false)" "$f")" = 2 ] && ! grep -qF "root.clicked()" "$f"' _ "$ROOT/shell/components/Button.qml"
check "a library that throws while it loads is a failed check" bash -c 'd=$(mktemp -d); echo "throw new Error(\"x\")" > "$d/bad.js"; out=$(ROOT="'"$ROOT"'" bash -c "source <(sed -n \"/^js()/,/^}/p\" \"'"$ROOT"'/tests/shell_logic_test.sh\"); js \"$d/bad.js\" \"ok(\\\"never\\\", true)\""); rm -rf "$d"; [ "$out" != "${out#FAIL cannot load}" ]'
check "ADR 0318 (Greptile on #377): the card is placed by the bar's edge, never only top or bottom" bash -c 'f=$1; grep -qF "DriveAsk.place(Ui.barEdge, Ui.barReach, 12)" "$f" && ! grep -q "barOnTop" "$f"' _ "$ROOT/shell/bar/DriveAsk.qml"

check "ADR 0214: the Display page reads its words from Display.js" grep -qF 'import "../../services/Display.js" as Display' "$ROOT/shell/panels/display/DisplayPage.qml"

# ---- ADR 0215: what the Battery panel says
B=$ROOT/shell/services/Battery.js
tally < <(TZ=UTC js "$B" '
const base = { percent: 76, charging: false, full: false, plugged: false, minutes: 214, watts: 8.4, limit: 0 };
const at = Date.UTC(2026, 11, 17, 22, 0);
ok("0215: duration", duration(214) === "3h 34m" && duration(45) === "45m" && duration(0) === "" && duration(null) === "");
ok("0215: clock after", clockAfter(at, 214) === "01:34" && clockAfter(at, 5) === "22:05");
ok("0215: time left", headline(base) === "3h 34m left" && headline(Object.assign({}, base, { minutes: 0 })) === "On battery");
ok("0215: charging", headline(Object.assign({}, base, { charging: true, plugged: true, minutes: 52 })) === "Full in 52m" && headline(Object.assign({}, base, { charging: true, plugged: true, minutes: 0 })) === "Charging");
ok("0215: with the limit", headline(Object.assign({}, base, { charging: true, plugged: true, minutes: 20, limit: 80 })) === "Stops at 80%" && headline(Object.assign({}, base, { percent: 80, plugged: true, minutes: 0, limit: 80 })) === "Held at 80%");
ok("0215: full", headline(Object.assign({}, base, { full: true, plugged: true, percent: 100 })) === "Fully charged" && headline(Object.assign({}, base, { plugged: true, minutes: 0 })) === "Plugged in");
ok("0286: only the clock under how long", clockLine(base, at) === "Until 01:34" && clockLine(Object.assign({}, base, { charging: true, plugged: true, minutes: 52 }), at) === "Full at 22:52" && clockLine(Object.assign({}, base, { charging: true, plugged: true, minutes: 52, limit: 80 }), at) === "80% at 22:52" && clockLine(Object.assign({}, base, { minutes: 0 }), at) === "" && clockLine(Object.assign({}, base, { plugged: true }), at) === "" && clockLine(Object.assign({}, base, { full: true }), at) === "" && typeof subline === "undefined");
ok("0215: low", warning(12, false, false) === "Plug in soon" && warning(4, false, false) === "Plug in now" && warning(12, true, true) === "" && warning(40, false, false) === "");
ok("0296: used on battery sums the falls off power only", usedOnBattery([{ y: 0.9, charging: false }, { y: 0.7, charging: false }, { y: 0.6, charging: true }, { y: 0.95, charging: true }, { y: 0.8, charging: false }, { y: 0.75, charging: false }]) === 25 && usedOnBattery([]) === 0 && usedOnBattery(null) === 0);
ok("0296: watts and watt-hours in the fewest true digits", wattsWords(11.43) === "11.4 W" && wattsWords(0.8) === "0.8 W" && wattsWords(26.4) === "26 W" && wattsWords(0) === "" && whWords(49.21) === "49.2 Wh" && whWords(74) === "74 Wh" && whWords(0) === "");
ok("0286: health said only when worn", wornLine(91) === "" && wornLine(80) === "" && wornLine(0) === "" && wornLine(65) === "Battery worn · holds 65% of new" && wornLine(50.4) === "Battery needs replacing · holds 50% of new" && typeof healthWord === "undefined");
ok("0215: mode lines", modeLine("power-saver") !== "" && modeLine("balanced") !== "" && modeLine("performance") !== "" && modeLine("x") === "");
ok("0261: a held pick", modeLine("performance", true) === "Held until you plug in, unplug or run low." && modeLine("performance", false) === modeLine("performance"));
const auto = { on: true, target: "balanced" };
ok("0261: held only against a running choice", held(auto, "performance") && !held(auto, "balanced") && !held({ on: false, target: "balanced" }, "performance") && !held({ on: true, target: null }, "performance") && !held(null, "performance") && !held(auto, null));
const pts = historyPoints([[1000, 76, 2], [700, 90, 2], [400, 100, 4], [100, 50, 1], [50, 40, 1], [500, 0, 2]], 100, 1000);
ok("0215: history points", pts.length === 4 && pts[0].x === 0 && pts[3].x === 1 && pts[3].y === 0.76 && pts[0].charging && !pts[3].charging);
const sp = chargingSpans(pts);
ok("0215: time on power", sp.length === 1 && sp[0][0] === 0 && Math.abs(sp[0][1] - 0.6666) < 0.001 && chargingSpans([]).length === 0);
ok("0278: the limit, three ways", limitMode(true, false) === "limit" && limitMode(true, true) === "limit" && limitMode(false, true) === "once" && limitMode(false, false) === "full" && chargeOptions(80).map(o => o.id).join() === "limit,once,full" && chargeOptions(80).map(o => o.label).join() === "80%,100% once,100%" && typeof limitOptions === "undefined");
ok("0286: the modes, short; performance only where the hardware has it", modeOptions(true).map(o => o.label).join() === "Saver,Balanced,Performance" && modeOptions(false).map(o => o.id).join() === "power-saver,balanced");
const day = [{ x: 0, y: 0.5, charging: false }, { x: 0.5, y: 0.8, charging: true }, { x: 0.9995, y: 0.79, charging: false }];
const wn = withNow(day, 76, false);
const pa = plotArea(300, 72, 8), yAt = y => pa.top + (1 - y) * (pa.bottom - pa.top);
ok("0286 (#340 review): the dot and its halo stay whole at 0% and 100%", pa.w === 292 && yAt(0) + 7.5 <= 72 && yAt(1) - 7.5 >= 0 && plotArea(10, 4, 8).bottom >= plotArea(10, 4, 8).top);
ok("0286: the curve ends at the charge shown", wn.length === 3 && wn[2].x === 1 && wn[2].y === 0.76 && wn[1].y === 0.8 && withNow([], 76, false).length === 0);
const flat = [0, 0.25, 0.5, 0.75, 1].map(x => ({ x: x, y: x < 0.5 ? 0.4 : 0.8, charging: false }));
const segs = smoothSegments(flat);
ok("0286: the curve never overshoots", segs.length === 4 && segs.every(s => [s[1], s[3], s[5], s[7]].every(v => v >= 0.4 - 1e-9 && v <= 0.8 + 1e-9)) && segs[3][3] === 0.8 && segs[3][5] === 0.8 && smoothSegments(flat.slice(0, 1)).length === 0);
const sf = soften(flat, 1);
ok("0286: softened readings keep their ends", sf[0].y === 0.4 && sf[4].y === 0.8 && Math.abs(sf[2].y - (0.4 + 0.8 + 0.8) / 3) < 1e-9 && soften(flat, 0) === flat);
ok("0278: once is over at the next full charge", onceDone(4, 80) && onceDone(1, 99) && !onceDone(1, 98) && !onceDone(2, 60));
ok("0278: what each choice says", limitSaid("limit", 80) === "Stops at 80%" && limitSaid("once", 80) === "Charges to 100% once" && limitSaid("full", 80) === "Charges to 100%" && limitSaid("x", 80) === "");
const hp = historyPoints([[1000, 76, 2], [400, 100, 4]], 100, 1000);
ok("0292: each reading keeps its time", hp[0].t === 400 && hp[1].t === 1000 && withNow(hp, 70, false, 1010)[1].t === 1010);
ok("0292: two ranges", rangeOptions().map(o => o.id).join() === "6,24" && rangeOptions().map(o => o.label).join() === "6h,24h" && rangeWords(24) === "Last 24 hours" && rangeWords(6) === "Last 6 hours");
ok("0292 (#346 review): an empty range says so", rangeWords(6, true) === "No readings in the last 6 hours" && rangeWords(6, false) === "Last 6 hours");
ok("0292 (#346 review): one map for the pointer and the hours, mirrored right to left", pixelAt(0.5, 300, 292, false) === 146 && pixelAt(1, 300, 292, false) === 292 && pixelAt(1, 300, 292, true) === 8 && pixelAt(0, 300, 292, true) === 300
   && shareAt(146, 300, 292, false) === 0.5 && shareAt(8, 300, 292, true) === 1 && shareAt(pixelAt(0.3, 300, 292, true), 300, 292, true) === 0.3 && shareAt(-5, 300, 292, false) === 0 && shareAt(400, 300, 292, false) === 1);
const day0 = Date.UTC(2026, 11, 23, 21, 40) / 1000;
const tk = hourTicks(day0 - 24 * 3600, day0, 24), tk6 = hourTicks(day0 - 6 * 3600, day0, 6);
ok("0292: hours every 6 over a day, every 2 over six hours, clear of the edges", tk.map(t => t.label).join() === "00:00,06:00,12:00,18:00" && tk.every(t => t.x >= 0.06 && t.x <= 0.86) && tk6.map(t => t.label).join() === "18:00,20:00");
ok("0292: the readout snaps to a real reading", nearest([{ x: 0 }, { x: 0.4 }, { x: 1 }], 0.62) === 1 && nearest([{ x: 0 }, { x: 0.4 }, { x: 1 }], 0.71) === 2 && nearest([], 0.5) === -1);
ok("0292: when, on the clock", whenWords(day0 - 30, day0) === "Now" && whenWords(day0 - 3600, day0) === "20:40" && whenWords(day0 - 23 * 3600, day0) === "Yesterday 22:40");
ok("0292: the reading in words", readingLine({ t: day0 - 3600, y: 0.764, charging: true }, day0) === "20:40 · 76% · On power" && readingLine({ t: day0 - 7200, y: 0.5, charging: false }, day0) === "19:40 · 50%" && readingLine(null, day0) === "");
ok("0292: a bolt only on a stretch wide enough", boltSpots([[0.1, 0.3], [0.5, 0.52]], 0.05).join() === "0.2" && boltSpots([], 0.05).length === 0);
const cs = smoothSegments([{ x: 0, y: 0.2 }, { x: 0.5, y: 0.6 }, { x: 1, y: 0.6 }]);
ok("0292: the bolt sits on the curve", Math.abs(curveY(cs, 0) - 0.2) < 1e-6 && Math.abs(curveY(cs, 0.5) - 0.6) < 1e-6 && Math.abs(curveY(cs, 0.75) - 0.6) < 1e-6 && curveY([], 0.5) === 0);
')
check "ADR 0215: the Battery page reads its words from Battery.js" grep -qF 'import "../../services/Battery.js" as Battery' "$ROOT/shell/panels/battery/BatteryPage.qml"

# ---- ADR 0217: the Simurvan menu's words, sums and sections
M=$ROOT/shell/services/MenuText.js
LA=$ROOT/shell/launcher/Launcher.qml
tally < <(js "$M" '
ok("0217: a sum is answered", calc("2+3*4") === 14 && calc("(1.5+2)^2") === 12.25 && calc("7 × 6") === 42 && calc("10/4") === 2.5);
ok("0217: powers, minus and remainders", calc("2^-1") === 0.5 && calc("-3+1") === -2 && calc("10 % 3") === 1);
ok("0217: a share of a number", calc("15% of 80") === 12);
ok("0217: Persian digits are digits", calc("۲+۲") === 4);
ok("0217: thousands commas are read", calc("1,000*3") === 3000);
ok("0217: a word, a lone number or half a sum is not a sum", calc("firefox") === null && calc("5") === null && calc("2+") === null && calc("-5") === null && calc("") === null);
ok("0217: no answer when there is none", calc("1/0") === null);
ok("0217: never run as code", calc("alert(1)") === null && calc("2+constructor") === null && calc("1;2") === null);
ok("0217: the answer written plainly", calcText(calc("0.1+0.2")) === "0.3" && calcText(123456789000) === "123,456,789,000" && calcText(-1234.5) === "-1,234.5");
ok("0217: Enter copies the plain number", calcCopy(123456789000) === "123456789000");
const m = marks("fi", "Files");
ok("0217: a match at the start is lit", m.length === 2 && m[0][0] === "Fi" && m[0][1] && m[1][0] === "les" && !m[1][1]);
ok("0217: a match at a word start is lit", JSON.stringify(marks("off", "LibreOffice Calc")) === JSON.stringify([["Libre", false], ["Off", true], ["ice Calc", false]]) && marks("ca", "LibreOffice Calc")[1][0] === "Ca");
ok("0217: letters in order are lit one by one", JSON.stringify(marks("ff", "Firefox")) === JSON.stringify([["F", true], ["ire", false], ["f", true], ["ox", false]]));
ok("0217: nothing typed, nothing lit", marks("", "Files").length === 1 && !marks("", "Files")[0][1]);
ok("0217: the lit title is escaped", marked("<a", "<a>b", "#fff") === "<font color=\"#fff\"><b>&lt;a</b></font>&gt;b");
const r = sectioned([{ kind: "Panel", title: "Wi-Fi" }, { kind: "App", title: "Firefox" }, { kind: "Switch", title: "Quiet" }, { kind: "Panel", title: "Display" }, { kind: "Session", title: "Lock" }]);
ok("0217: results in sections, the best hit first", r.map(x => x.title).join("|") === "Settings|Wi-Fi|Display|Apps|Firefox|Switches|Quiet|System|Lock");
ok("0217: a section says how many", r[0].kind === "Header" && r[0].count === 2 && r[3].count === 1);
ok("0217: moving skips the section names", firstRow(r) === 1 && nextRow(r, 2, 1) === 4 && nextRow(r, 4, -1) === 2 && nextRow(r, 8, 1) === 8 && nextRow(r, 1, -1) === 1);
ok("0217: no results, no sections", sectioned([]).length === 0);
const apps = [{ id: "app:a", title: "A" }, { id: "app:b", title: "B" }, { id: "app:c", title: "C" }, { id: "app:d", title: "D" }];
const now = 1000000000;
const used = { "app:a": [10, now - 40 * 86400], "app:b": [3, now - 100], "app:c": [5, now - 3 * 86400] };
ok("0217: the apps used most, by how often and how lately", frequent(apps, used, now, 6).map(x => x.id).join() === "app:b,app:c,app:a");
ok("0217: at most n, never one never used", frequent(apps, used, now, 2).length === 2 && frequent(apps, {}, now, 6).length === 0);
ok("0217: the apps grid moves in two directions", gridMove(7, 13, 6, "up") === 1 && gridMove(1, 13, 6, "down") === 7 && gridMove(8, 13, 6, "down") === 12 && gridMove(12, 13, 6, "down") === 12 && gridMove(2, 13, 6, "right") === 3 && gridMove(12, 13, 6, "right") === 12);
ok("0217: Left from the first column goes back", gridMove(6, 13, 6, "left") === -1 && gridMove(7, 13, 6, "left") === 6);
')
check "ADR 0217: the menu reads its words from MenuText.js" grep -qF 'import "../services/MenuText.js" as MenuText' "$LA"
check "ADR 0217: search results fall into sections, the sum on the first row" bash -c 'grep -qF "MenuText.sectioned(Menu.search(text))" "$1" && grep -qF "kind: \"Calc\"" "$1" && grep -qF "\"wl-copy\", \"--\", MenuText.calcCopy" "$1"' _ "$LA"
check "ADR 0217: the letters that matched are lit" bash -c 'grep -qF "MenuText.marked(win.query, live.control ? live.control.label : row.modelData.title, Theme.accent)" "$1" && grep -qF "Text.StyledText" "$1"' _ "$LA"
check "ADR 0217: the apps used most, at rest, Alt+1 to Alt+6" bash -c 'grep -qF "MenuText.frequent(" "$1" && grep -qF "k >= Qt.Key_1 && k <= Qt.Key_6" "$1"' _ "$LA"
check "ADR 0217: Apps is a grid of icons; Left from its first column goes back" bash -c 'grep -qF "GridView {" "$1" && grep -qF "MenuText.gridMove(win.current, n, cols, key)" "$1" && grep -qF "if (to < 0)" "$1"' _ "$LA"
# changed (ADR 0245): rows 15 px, the answer to a sum 26 px, scaled with the text size
check "ADR 0217: no description lines under the names; the names are larger" bash -c '! grep -qE "row\.sub|MenuText\.summary|genericName" "$1" && grep -qF "font.pixelSize: Math.round((row.isSum ? 26 : 15) * Appearance.textScale)" "$1"' _ "$LA"
# changed (ADR 0245): one size for every view and page, width and height, so the card never resizes
check "ADR 0217: one width for every view" bash -c 'grep -qF "width: Math.min(Ui.menuAlone ? 876 : 980, win.width - 64)" "$1" && grep -qF "height: Math.min(600, win.height - 96)" "$1" && ! grep -qE "Ui\.menuPage === \"appearance\" \? Math\.min" "$1"' _ "$LA"
check "ADR 0217: the line icons stand alone, bolder, no square behind them" bash -c 'grep -qF "weight: 2" "$1" && ! grep -qF "Theme.accentSoft : Qt.rgba(Theme.raised.r" "$1" && grep -qF "strokeWidth: root.weight" "$2" && grep -qF "property real weight: 1.75" "$2"' _ "$LA" "$ROOT/shell/components/Icon.qml"
# changed (ADR 0245): the groups are sections of the tabs, so no chevrons; the live word stays
check "ADR 0217: no word beside a group and no name at the top, only names and chevrons" bash -c '! grep -qF "\"Simurvan\" :" "$1" && ! grep -qF "case \"group:" "$1" && ! grep -qF "chevron-right" "$1" && grep -qF "row.isSum || row.header ? \"\" : win.hint" "$1"' _ "$LA"
# changed (ADR 0245): the ranking moved to MenuText.rank, run in node below
# changed (ADR 0303 review): the 45% is measured within each tier
check "ADR 0217: scattered letters do not crowd out real matches" grep -qF "!(x[2] < best[x[3]] * 0.45)" "$M"

# ---- ADR 0245: the shell's own look: the menu's index, tabs, greeting and home
ACTION_GROUPS=$(python3 -c 'import json,sys; print(json.dumps([g["id"] for g in json.load(open(sys.argv[1]))["groups"]]))' "$ROOT/system/usr/share/simurvan/actions.json")
tally < <(js "$M" "
const groups = $ACTION_GROUPS;
"'
ok("0245: folding: case, Arabic yeh and kaf, Persian digits, the joiner", fold("Files") === "files" && fold("كيبورد") === "کیبورد" && fold("۱۲") === "12" && fold("می\u200Cخواهم") === "می خواهم" && fold(null) === "");
ok("0303: folding: accents, Arabic and Hebrew marks, final forms, presentation forms, the digits of every script", fold("Café") === "cafe" && fold("مَدرَسة") === "مدرسه" && fold("אָלֶף") === "אלפ" && fold("ΟΔΟΣ") === "οδοσ" && fold("\uFED3\uFE8E") === "فا" && fold("०१२") === "012" && fold("किताब") === "किताब");
ok("0303: the sound of a word meets across scripts", skeleton("firefox") === "frfks" && skeleton("fayrfaks") === "frfks" && skeleton("wi-fi") === "w f" && skeleton("obsidian") === "absdn" && skeleton("awbsydyn") === "absdn" && skeleton("avvsydy\x27n") === "absdn");
ok("0303: an opening letter with no Latin letters of its own reads as its vowel", latinOf("اوبسیدین", { "ا": "", "و": "w", "ب": "b", "س": "s", "ی": "y", "د": "d", "ن": "n" }) === "awbsydyn" && latinOf("فا", { "ف": "f", "ا": "" }) === "f");
ok("0303 review: a combining mark folds with its letter in the highlight map as in search", fold("か\u3099") === "が" && foldMap("か\u3099").s === "が" && JSON.stringify(foldMap("か\u3099").at) === "[0]" && foldMap("Café").s === fold("Café") && foldMap("e\u0301x").s === "ex" && JSON.stringify(foldMap("e\u0301x").at) === "[0,2]");
const kl = indexed([{ id: "app:fx", title: "فایرفاکس", words: "" }], { fx: { n: ["firefox", "فایرفاکس"], l: ["fayrfaks"], s: ["frfks"] } });
ok("0303 review: an app shown in another language is found by the keys reading of its other names", rank(kl, "بهقثبخط", {}, 1e9, 5, { layouts: { ir: { "ب": "f", "ه": "i", "ق": "r", "ث": "e", "خ": "o", "ط": "x" } }, latin: {}, mine: ["ir"], why: {} }).length === 1);
ok("0303 review: the variants as the keys run takes them, the same text for the same layouts", variantsOf([{ layout: "us", variant: "" }, { layout: "ir", variant: "pes_keypad" }]) === "ir:pes_keypad" && variantsOf([{ layout: "us", variant: "" }]) === "" && variantsOf(null) === "" && variantsOf([{ layout: "ir", variant: "pes_keypad" }]) === variantsOf([{ layout: "ir", variant: "pes_keypad" }]));
ok("0303: the user own layouts are read first", onKeys("т", { mk: { "т": "t" }, ru: { "т": "t" } }, ["ru"])[0][1] === "ru" && onKeys("т", { mk: { "т": "t" }, ru: { "т": "t" } })[0][1] === "mk");
ok("0303: what was typed, read on the keys of another layout, and back", JSON.stringify(onKeys("بهقث", { ir: { "ب": "f", "ه": "i", "ق": "r", "ث": "e" } })) === JSON.stringify([["fire", "ir"]]) && JSON.stringify(offKeys("fire", { ir: { "ب": "f", "ه": "i", "ق": "r", "ث": "e", "إ": "F" } }, ["ir"])) === JSON.stringify([["بهقث", "ir"]]));
const kx = indexed([{ id: "app:fx", title: "Firefox", words: "" }, { id: "app:fl", title: "Files", words: "" }], { fx: { n: ["firefox", "فایرفاکس"], l: ["fayrfaks"], s: ["frfks"] } });
const why = {};
ok("0303: an app is found by its name in another language, and the way it was found is said", rank(kx, "فایرف", {}, 1e9, 5)[0].id === "app:fx" && rank(kx, "بهقث", {}, 1e9, 5, { layouts: { ir: { "ب": "f", "ه": "i", "ق": "r", "ث": "e" } }, latin: {}, mine: [], why: why })[0].id === "app:fx" && why["app:fx"] === "keys:ir");
ok("0303 review: the digits of scripts past U+FFFF fold too, read as whole code points", fold("\u{1E951}") === "1" && fold("\u{11066}\u{1E959}") === "09" && fold("\u{16D71}x") === "1x" && rank(indexed([{ id: "app:1p", title: "1Password", words: "" }]), "\u{1E951}", {}, 1e9, 5).length === 1);
ok("0303 review: a keys run asked for while one runs is run once after it, never lost and never doubled", (() => {
    let st = { running: false, again: false }, starts = 0;
    const step = ev => { const r = rekeyStep(st, ev); st = r.state; if (r.start) starts++; };
    step("due"); step("due"); step("due"); const during = starts;
    step("exited"); const after = starts; step("exited"); const idle = starts;
    return during === 1 && after === 2 && idle === 2 && !st.running && !st.again;
})());
const kn = indexed([{ id: "app:note", title: "Note", words: "" }, { id: "app:net", title: "Internet", words: "" }]);
ok("0303 review: a match as typed comes before a sound match, even a used one", rank(kn, "net", {}, 1e9, 5)[0].id === "app:net" && rank(kn, "net", { "app:note": [99, 1e9 - 60] }, 1e9, 5)[0].id === "app:net" && rank(kn, "net", {}, 1e9, 5).length === 2);
const items = [{ id: "app:t", title: "Terminal", words: "shell console" }, { id: "panel:wifi", title: "Wi-Fi", words: "wireless network" }, { id: "app:f", title: "Files", words: "folders" }, { id: "app:fx", title: "Firefox", words: "browser web" }, { id: "app:k", title: "كيبورد", words: "" }];
const ix = indexed(items);
ok("0245: the index holds every item, folded once", ix.length === 5 && ix[4].t === "کیبورد" && ix[0].it === items[0]);
ok("0245: a word start ranks first", rank(ix, "term", {}, 1e9, 5)[0].id === "app:t" && rank(ix, "net", {}, 1e9, 5)[0].id === "panel:wifi");
ok("0245: letters in order still find (ff, Firefox)", rank(ix, "ff", {}, 1e9, 5).map(x => x.id).indexOf("app:fx") >= 0);
ok("0245: use lifts an entry among equals", rank(ix, "f", { "app:fx": [9, 1e9 - 60] }, 1e9, 5)[0].id === "app:fx" && rank(ix, "f", {}, 1e9, 5)[0].id === "app:f");
ok("0245: Persian typed either way finds it", rank(ix, "کیب", {}, 1e9, 5)[0].id === "app:k" && rank(ix, "كيب", {}, 1e9, 5)[0].id === "app:k");
ok("0245: nothing typed or nothing found, nothing back; never more than asked", rank(ix, "", {}, 1e9, 5).length === 0 && rank(ix, "zzzz", {}, 1e9, 5).length === 0 && rank(ix, "e", {}, 1e9, 2).length === 2);
ok("0372: the menu has no greeting", typeof greeting === "undefined");
const homed = groups.map(g => tabs.filter(t => t.groups.indexOf(g) >= 0).length);
// ADR 0341: the switches and the tools live in the Shelf, in no tab.
const shelved = ["switches", "tools"];
ok("0245: every group of actions.json lives in exactly one tab (ADR 0341: the shelf groups in none)", groups.length > 0 && groups.every((g, i) => homed[i] === (shelved.indexOf(g) >= 0 ? 0 : 1)) && tabs.every(t => t.groups.every(g => groups.indexOf(g) >= 0)));
ok("0245: the tabs, in order (ADR 0342: Clipboard and Emoji are pickers; ADR 0340: Settings is System)", tabs.map(t => t.title).join() === "Apps,System,Install,Power" && tabOf("style") === "settings" && tabOf("system") === "power" && tabOf("switches") === "" && tabOf("nope") === "");
const rows = tabRows("settings", g => g === "setup" ? [{ id: "a", title: "A" }] : g === "style" ? [{ id: "b", title: "B" }, { id: "c", title: "C" }] : [], g => g.toUpperCase());
ok("0245: a tab lists its groups as sections, empty ones left out", rows.map(r => r.kind === "Header" ? "#" + r.title + r.count : r.id).join() === "#SETUP1,a,#STYLE2,b,c");
ok("0245: a tab of one group has no section name", tabRows("install", g => [{ id: "x" }], g => g).map(r => r.id).join() === "x" && tabRows("nope", g => [], g => g).length === 0);
ok("0245: the home moves in its two rows", homeMove(0, 6, 3, "left") === 0 && homeMove(5, 6, 3, "right") === 5 && homeMove(6, 6, 3, "left") === 6 && homeMove(8, 6, 3, "right") === 8 && homeMove(2, 6, 3, "right") === 3);
ok("0245: Up and Down go to the nearest tile of the other row", homeMove(0, 6, 3, "down") === 6 && homeMove(5, 6, 3, "down") === 8 && homeMove(8, 6, 3, "up") === 5 && homeMove(7, 6, 3, "up") <= 3 && homeMove(7, 6, 3, "up") >= 2 && homeMove(2, 6, 3, "up") === 2 && homeMove(7, 6, 3, "down") === 7);
ok("0245: no apps used yet, the tiles alone", homeMove(0, 0, 3, "up") === 0 && homeMove(1, 0, 3, "right") === 2 && homeMove(0, 0, 0, "down") === 0);
ok("0245: the count leaves out sections and the sum", found([{ kind: "Calc" }, { kind: "Header" }, { kind: "App" }, { kind: "Panel" }]) === 2 && found(null) === 0);
ok("0245: a theme name as written", themeName("sunset") === "Sunset" && themeName("") === "" && themeName(undefined) === "");
ok("0245: a match found by folding is lit in the title itself", JSON.stringify(marks("کیب", "كيبورد")) === JSON.stringify([["كيب", true], ["ورد", false]]) && marks("FI", "Files")[0][0] === "Fi" && JSON.stringify(marks("İst", "İstanbul")) === JSON.stringify([["İst", true], ["anbul", false]]));
const fm = foldMap("Aİك");
ok("0245: the folded title maps back to the title", fm.s === fold("Aİك") && fm.at.length === fm.s.length && fm.at[0] === 0 && fm.at[fm.at.length - 1] === 2 && foldMap("").s === "");
ok("0245: a row shrinks to fit a narrow screen, never under its least", fit(2000, 92, 7, 10, 0.6) === 1 && Math.abs(fit(560, 92, 7, 10, 0.6) - (560 - 60) / 644) < 1e-9 && fit(200, 92, 7, 10, 0.6) === 0.6 && fit(500, 92, 0, 10, 0.6) === 1);
')
# #360 review: the variants the user types with get their own tables; the
# shell builds the arguments with what its QML engine has (no flatMap).
check "ADR 0303 review: the keys run asked for during a run is run after it (MenuText.rekeyStep), read from the process itself" bash -c 'grep -qF "MenuText.rekeyStep({ running: ev === \"exited\" || keyer.running, again: root.rekeyAgain }, ev)" "$1" && grep -qF "onTriggered: root.rekeyOn(\"due\")" "$1" && grep -qF "root.rekeyOn(\"exited\");" "$1" && ! grep -qF "onTriggered: keyer.running = true" "$1"' _ "$ROOT/shell/services/Menu.qml"
check "ADR 0303: the keys run gets the user's variants, and runs again only when they change (not on a switch of the layout in use)" bash -c 'grep -qF "const v = MenuText.variantsOf(Keyboard.layouts);" "$1" && grep -qF "if (v === root.variants)" "$1" && grep -qF "property string variants: \"\"" "$1" && grep -qF "a.concat([\"--variant\", v])" "$1" && ! grep -qF "onVariantsChanged" "$1" && ! grep -rqF ".flatMap(" "$2"' _ "$ROOT/shell/services/Menu.qml" "$ROOT/shell"
check "ADR 0245: the menu searches Menu.qml's index, with MenuText.rank" bash -c 'grep -qF "MenuText.rank(root.index, query" "$1" && grep -qF "MenuText.indexed(root.items, root.keys.apps)" "$1"' _ "$ROOT/shell/services/Menu.qml"
check "ADR 0245: the home's rows shrink to fit the card, never clipped" bash -c 'grep -qF "MenuText.fit(content.width, 92, rowA, 10, 0.6)" "$1" && [[ $(grep -c "well: Math.round(92 \* win.fitA) - 24" "$1") -ge 2 ]] && [[ $(grep -c "Math.round(172 \* win.fitB)" "$1") -ge 3 ]] && grep -qF "Math.round(260 * win.fitB)" "$1"' _ "$LA"
check "ADR 0245: a page inside the card follows the keyboard's focus (ScrollList)" bash -c 'grep -qF "ScrollList {" "$1" && grep -qF "id: pageScroll" "$1" && ! grep -qE "^\s*Flickable \{" "$1" && grep -qF "onActiveFocusItemChanged" "$2" && grep -qF "root.reveal(f)" "$2"' _ "$LA" "$ROOT/shell/components/ScrollList.qml"
check "ADR 0245: the tabs come from MenuText.tabs, the strip from them" bash -c 'grep -qF "readonly property var tabs: MenuText.tabs" "$1" && grep -qF "model: Menu.tabs" "$2" && grep -qF "MenuTab {" "$2"' _ "$ROOT/shell/services/Menu.qml" "$LA"

# ---- ADR 0255: every part of the menu by keyboard. Tab walks the search,
# what is under it and the strip of tabs (Settings, Install, Power...);
# in the strip Up/Down choose and Enter or Space opens; in a right-to-left
# menu Left and Right follow the mirrored rows.
tally < <(js "$ROOT/shell/services/MenuText.js" '
ok("0255: Tab walks search, body, tabs and round again", zoneStep("search", 1) === "body" && zoneStep("body", 1) === "rail" && zoneStep("rail", 1) === "search");
ok("0255: Shift+Tab walks back", zoneStep("search", -1) === "rail" && zoneStep("rail", -1) === "body" && zoneStep("body", -1) === "search" && zoneStep("nope", 1) === "body");
ok("0255: Tab and Shift+Tab move from every place", ["search", "body", "rail"].every(z => zoneKey("tab", { zone: z }).zone === zoneStep(z, 1) && zoneKey("backtab", { zone: z }).zone === zoneStep(z, -1)));
const R = (key, rail) => zoneKey(key, { zone: "rail", rail: rail, tabs: 5, atStart: false });
ok("0255: in the tabs Up and Down choose, never past an end", R("down", 0).rail === 1 && R("up", 1).rail === 0 && R("up", 0).rail === 0 && R("down", 4).rail === 4 && R("home", 3).rail === 0 && R("end", 1).rail === 4);
ok("0255: Settings, Install and Power open by Enter or Space", R("enter", 1).pick === 1 && R("space", 3).pick === 3 && R("enter", 4).pick === 4 && R("space", 9).pick === 4);
ok("0255: from the tabs the arrow inward goes to the rows (ADR 0342: Esc closes, in keyOwner)", R("right", 2).zone === "body" && R("escape", 2) === null && R("left", 2) === null);
ok("0255: typing in the tabs goes to the search field", R("a", 2) === null && R("", 2) === null);
const B = (key, atStart) => zoneKey(key, { zone: "body", rail: 0, tabs: 5, atStart: atStart });
ok("0255: on the rows Space opens the one chosen", B("space", false).activate === true);
ok("0255: the arrow toward the tabs from the start edge reaches them", B("left", true).zone === "rail" && B("left", false) === null && B("right", true) === null);
ok("0255: Enter, Esc and Up/Down stay with the view", B("enter", true) === null && B("escape", true) === null && B("up", true) === null && B("down", false) === null);
const S = key => zoneKey(key, { zone: "search", rail: 0, tabs: 5, atStart: true });
ok("0255: in the search field only Tab moves on: Space, Left and Right edit the words", S("space") === null && S("left") === null && S("right") === null && S("enter") === null && S("tab").zone === "body");
ok("0255: right to left, Left and Right swap as the rows are drawn", screenArrow("left", true) === "right" && screenArrow("right", true) === "left" && screenArrow("up", true) === "up" && screenArrow("left", false) === "left" && screenArrow("", true) === "");
ok("0255: right to left, Right from the first tile reaches the tabs on the right", zoneKey(screenArrow("right", true), { zone: "body", atStart: true }).zone === "rail" && zoneKey(screenArrow("left", true), { zone: "rail", rail: 0, tabs: 5 }).zone === "body");
ok("0255: the first tile of either home row is at the start edge", homeAtStart(0, 7) && homeAtStart(7, 7) && !homeAtStart(3, 7) && !homeAtStart(8, 7));
ok("0255: an empty strip stays put", railMove(3, 0, "down") === 0);
// Who answers a key (Greptile on #305): the Sound tile slider, then a
// page open behind the strip, then the walk, then typing, then the view.
const K = (o) => keyOwner(Object.assign({ name: "", zone: "body", page: false, rail: 0, tabs: 5, atStart: false, types: false, erases: false, slider: false, ctrl: false, alt: false }, o));
ok("0255: Space on the Sound tile mutes, never types a blank", K({ name: "space", types: true, slider: true }).owner === "slider" && K({ name: "left", slider: true }).owner === "slider");
ok("0255: elsewhere on the rows Space opens; in the search it types", K({ name: "space", types: true }).owner === "zone" && K({ name: "space", types: true }).act.activate === true && K({ name: "space", types: true, zone: "search" }).owner === "type");
ok("0255: a letter types, Tab walks, Ctrl+J is the view", K({ types: true }).owner === "type" && K({ name: "tab" }).act.zone === "rail" && K({ ctrl: true }).owner === "view" && K({ name: "tab", ctrl: true }).owner === "view");
ok("0255: typing on the strip with a page open closes the page and searches", K({ zone: "rail", page: true, types: true }).owner === "type" && K({ zone: "rail", page: true, types: true }).closePage === true && K({ zone: "rail", page: true, erases: true }).closePage === true);
ok("0255: typing on the strip with no page open keeps the menu as it is", K({ zone: "rail", types: true }).owner === "type" && K({ zone: "rail", types: true }).closePage === false && K({ zone: "rail", erases: true }).owner === "type");
ok("0255: Backspace edits the search from the strip only; under the search the view takes it", K({ erases: true }).owner === "view" && K({ zone: "search", erases: true }).owner === "view");
ok("0255: with a page open, Tab, Shift+Tab and the arrow inward go back into the page; Esc closes (ADR 0342)", ["tab", "backtab", "right"].every(n => K({ zone: "rail", page: true, name: n }).act.zone === "search") && K({ zone: "rail", page: true, name: "escape" }).owner === "close" && K({ zone: "rail", page: true, name: "escape", ctrl: true }).owner === "close");
ok("0255: with a page open the strip still walks its tabs", K({ zone: "rail", page: true, name: "down", rail: 1 }).act.rail === 2 && K({ zone: "rail", page: true, name: "enter", rail: 3 }).act.pick === 3);
')
MT=$ROOT/shell/components/MenuTab.qml
check "ADR 0255: the rows and the strip both ask MenuText.keyOwner who answers a key" bash -c '[[ $(grep -c "const who = MenuText.keyOwner({" "$1") -eq 2 ]] && grep -qF "const arrow = MenuText.screenArrow(name, Ui.rightToLeft);" "$1" && grep -qF "atStart: win.home ? MenuText.homeAtStart(win.homeAt, a) : !win.appGrid" "$1" && [[ $(grep -c "win.applyZone(who.act);" "$1") -eq 2 ]] && grep -qF "win.searchFromStrip(event, who.closePage);" "$1"' _ "$LA"
check "ADR 0255: every tile of the menu says when it wears the ring (one ring at a time)" bash -c 'awk "/^ *(AppTile|LiveTile) \\{/{n++; d=1; r=0; next} d&&/^ *ring: /{r=1} d&&/^ *}/{d=0; if(r) m++} END{exit !(n>0 && n==m)}" "$1"' _ "$LA"
check "ADR 0255: Tab no longer steps a row (it walks the places); Ctrl+J/K still do" bash -c '! grep -qE "k === Qt.Key_Tab \|\| \(ctrl && k === Qt.Key_J\)|k === Qt.Key_Backtab \|\| \(ctrl && k === Qt.Key_K\)|\(ctrl && k === Qt.Key_J\) \|\| k === Qt.Key_Tab|\(ctrl && k === Qt.Key_K\) \|\| k === Qt.Key_Backtab" "$1" && grep -qF "(ctrl && k === Qt.Key_J)" "$1"' _ "$LA"
check "ADR 0255: each tab of the strip takes the keys, with the accent ring" bash -c 'grep -qF "activeFocusOnTab: true" "$1" && grep -qF "property bool ring: activeFocus" "$1" && grep -qF "visible: root.ring" "$1" && grep -qF "ring: win.zone === \"rail\" && win.railAt === index" "$2" && grep -qF "border.color: Theme.accent" "$1" && grep -qF "Accessible.focusable: true" "$1"' _ "$MT" "$LA"
check "ADR 0255: the strip answers its keys, and a tab reached by Tab from a page holds them" bash -c 'grep -qF "id: railTabs" "$1" && grep -qF "win.railKey(event);" "$1" && grep -qF "win.zone = \"rail\";" "$1" && grep -qF "const t = railTabs.itemAt(win.railAt);" "$1"' _ "$LA"
check "ADR 0255: the search pill, the rows and the tiles show where the keys are" bash -c 'grep -qF "border.width: win.zone === \"search\" && (win.searching || Ui.keysShown)" "$1" && grep -qF "selected: win.homeAt === index && win.zone !== \"rail\"" "$1" && grep -qF "selected: app.index === win.current && win.zone !== \"rail\"" "$1"' _ "$LA"
check "ADR 0255: Ctrl+Tab moves between the tabs from a page inside the card too (ADR 0342: alone, Tab goes between the pickers)" bash -c 'grep -qF "if (!ctrl || !tab)" "$1" && grep -qF "PickerKeys {" "$1"' _ "$LA"
check "ADR 0255: the pages Back is a Tab stop, Enter or Space presses it" bash -c 'grep -qF "activeFocusOnTab: root.tabStop" "$1" && grep -qF "FocusRing {}" "$1" && grep -qF "event.key === Qt.Key_Space" "$1" && [[ $(grep -c "label: \"Back to the menu\"; tabStop: true" "$2" "$3" | grep -c ":1") -eq 2 ]]' _ "$ROOT/shell/components/IconButton.qml" "$ROOT/shell/launcher/appearance/AppearanceView.qml" "$ROOT/shell/launcher/install/InstallView.qml"
check "ADR 0255: the menu's keys are pressed in CI (menu_keys_test.sh)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/menu_keys_test.sh) == *arch* ]]' _ "$ROOT"
check "ADR 0256: the bar's cells are pointed at in CI (bar_cell_test.sh)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/bar_cell_test.sh) == *arch* ]]' _ "$ROOT"
check "ADR 0255: Segmented and the keyboard chips move the way they are drawn right to left" bash -c 'grep -qF "root.LayoutMirroring.enabled ? Qt.Key_Right : Qt.Key_Left" "$1" && grep -qF "(k === Qt.Key_Right) !== root.LayoutMirroring.enabled" "$2"' _ "$ROOT/shell/components/Segmented.qml" "$ROOT/shell/launcher/keyboard/KeyboardView.qml"

# ---- ADR 0218: what the About and Time zone panels say
A=$ROOT/shell/services/About.js
tally < <(TZ=UTC js "$A" '
ok("0218: sizes in binary units", bytes(16514838528) === "15.4 GB" && bytes(512110190592) === "477 GB" && bytes(1023) === "1023 B" && bytes(0) === "" && bytes(undefined) === "");
ok("0218: how long it has run", uptime(3 * 86400 + 4 * 3600 + 60) === "3 days, 4 hours" && uptime(86400) === "1 day" && uptime(2 * 3600 + 5 * 60) === "2 hours, 5 minutes" && uptime(60) === "1 minute" && uptime(30) === "0 minutes" && uptime(-1) === "");
ok("0218: the disk line", disk(120 * 1073741824, 476 * 1073741824) === "120 GB free of 476 GB" && disk(1, 0) === "");
const m = { system: "Simurvan", version: "0.1.0-alpha.2", build: "2026-12-16", model: "Dell Latitude 5420", cpu: "Intel Core i5-1145G7", cores: 8, memory_bytes: 17179869184, gpus: ["Intel Iris Xe Graphics"], disk_bytes: 512110190592, disk_free_bytes: 300000000000, kernel: "6.12.4-arch1-1", boot: "UEFI", firmware_version: "1.23.0", hostname: "simurgh", uptime_seconds: 3700, architecture: "x86_64" };
const r = rows(m);
ok("0218, 0257: the rows, in the order of their groups (memory, disk and running time are the glance)", r.map(x => x[0]).join("|") === "Computer|Processor|Graphics|Firmware|Architecture|Kernel|Desktop shell" && r[1][1] === "Intel Core i5-1145G7" && r[1][2] === "8 threads" && r[3][1] === "UEFI 1.23.0");
ok("0218: what the machine did not say is left out, never made up", rows({ kernel: "6.12" }).map(x => x[0]).join() === "Kernel" && rows(null).length === 0);
ok("0218, 0257: copied as plain text with the version first", text(m).split("\n")[0] === "Simurvan 0.1.0-alpha.2" && text(m).split("\n")[1] === "Build: 2026-12-16" && text(m).indexOf("Architecture: x86_64\n") > 0);
const f = Object.assign({}, m, { channel: "testing", revision: "r1500.g0123abcd", built_at: 1797800000, quickshell_version: "0.3.2", hyprland_version: "0.52.1", memory_available_bytes: 8589934592, packages: 1043, installed_at: 1796700000, updated_at: 1797830000, displays: [{ name: "eDP-1", title: "BOE NE135", width: 2880, height: 1920, refresh: 119.98, scale: 2 }, { name: "DP-1", title: "", width: 2560, height: 1440, refresh: 59.94, scale: 1 }] });
ok("0257: the channel and the build, as people read them", channel("testing") === "Testing" && channel("stable") === "Stable" && channel("mine") === "" && channel(undefined) === "" && build("r1500.g0123abcd") === "1500 · 0123abcd" && buildLine(f) === "Build 1500 · 0123abcd, 20 December 2026" && buildLine({ build: "rolling" }) === "Build rolling" && buildLine({}) === "");
ok("0257: dates and screens", date(1797800000) === "20 December 2026" && isoDate(1797800000) === "2026-12-20" && date(0) === "" && screen(f.displays[0]) === "2880 × 1920 · 120 Hz · 2×" && screen(f.displays[1]) === "2560 × 1440 · 59.94 Hz" && screen({ width: 0, height: 0 }) === "" && hz(143.97) === "144 Hz");
const g = groups(f);
ok("0257: two groups, each row from the machine", g.map(x => x.title).join("|") === "This computer|Software" && g[0].rows.map(x => x[0]).join("|") === "Computer|Processor|Graphics|Displays||Firmware|Architecture" && g[0].rows[3][1] === "2880 × 1920 · 120 Hz · 2×" && g[0].rows[3][2] === "BOE NE135" && g[0].rows[4][3] === true && g[1].rows.map(x => x[0] + "=" + x[1]).join("|") === "Kernel=6.12.4-arch1-1|Desktop shell=0.1.0-alpha.2 · Quickshell 0.3.2|Compositor=Hyprland 0.52.1|Packages=1043|Installed=8 December 2026|Last update=21 December 2026");
const hy = Object.assign({}, f, { chassis: "laptop", cpu_sockets: 1, cpu_cores: 4, virtualization: "",
    displays: [{ name: "eDP-1", title: "BOE NE135", width: 2880, height: 1920, refresh: 120, scale: 2, builtin: true, inches: 13.5 }, { name: "DP-1", title: "Dell U2723QE", width: 3840, height: 2160, refresh: 60, scale: 1.5, builtin: false, inches: 27.2 }],
    graphics: [{ name: "Intel Iris Xe Graphics", driver: "i915", vram_bytes: 0, boot: true, screens: ["eDP-1"], software: false }, { name: "NVIDIA GeForce RTX 3050 Mobile", driver: "nvidia", vram_bytes: 4294967296, boot: false, screens: ["DP-1"], software: false }],
    batteries: [{ name: "BAT0", maker: "SMP", model: "5B10W13975", technology: "Li-poly", health_percent: 86, charge_percent: 76, cycles: 212, status: "Discharging" }],
    drives: [{ mount: "/data", total_bytes: 1099511627776, free_bytes: 549755813888 }] });
const hr = groups(hy)[0].rows.map(x => x.slice(0, 3).join("="));
ok("0257: a hybrid laptop: every card with the screen it shows, every screen, the battery, the other drive", hr.join("|") === "Computer=Dell Latitude 5420=Laptop|Processor=Intel Core i5-1145G7=4 cores · 8 threads|Graphics=Intel Iris Xe Graphics=shows eDP-1|=NVIDIA GeForce RTX 3050 Mobile=4 GB own memory · shows DP-1|Displays=2880 × 1920 · 120 Hz · 2×=BOE NE135 · eDP-1 · built-in · 13.5″|=3840 × 2160 · 60 Hz · 1.5×=Dell U2723QE · DP-1 · 27.2″|Battery=Health 86% · 212 cycles=SMP 5B10W13975 · Li-poly|Drive=/data=512 GB free of 1 TB|Firmware=UEFI 1.23.0=|Architecture=x86_64=");
const one = groups(Object.assign({}, hy, { graphics: [hy.graphics[0]], displays: [hy.displays[0]] }))[0].rows;
ok("0257: one card needs no mark, one screen no connector name", one[2][2] === "" && one[3][0] === "Display" && one[3][2] === "BOE NE135 · built-in · 13.5″");
const vm = { model: "QEMU Standard PC (Q35 + ICH9, 2009)", virtualization: "kvm", chassis: "", graphics: [{ name: "Virtio graphics 1050", driver: "virtio-pci", vram_bytes: 0, boot: true, screens: ["Virtual-1"], software: true }], batteries: [], drives: [], cpu: "QEMU Virtual CPU version 2.5+", cores: 2, cpu_cores: 0, cpu_sockets: 0 };
const vr = groups(vm)[0].rows.map(x => x.slice(0, 3).join("="));
ok("0257: a virtual machine: its hypervisor, its virtual adapter as it is, no battery", vr.join("|") === "Computer=QEMU Standard PC (Q35 + ICH9, 2009)=Virtual machine · KVM|Processor=QEMU Virtual CPU version 2.5+=2 threads|Graphics=Virtio graphics 1050=drawn on the processor" && groups({ virtualization: "oracle" })[0].rows[0].slice(0, 3).join("=") === "Computer=Virtual machine=VirtualBox" && hypervisor("somethingnew") === "somethingnew");
ok("0257: a desktop with no battery and no card the machine named has no such rows", groups({ chassis: "desktop", model: "X", batteries: [], graphics: [] })[0].rows.map(x => x.slice(0, 3).join("=")).join("|") === "Computer=X=Desktop" && groups({ gpus: ["Intel UHD"] })[0].rows[0].slice(0, 2).join("=") === "Graphics=Intel UHD");
ok("0257: a battery that says only its charge keeps a row, and a known kind with no model", JSON.stringify(groups({ batteries: [{ name: "BAT0", health_percent: null, cycles: null, charge_percent: 76, status: "Charging", maker: "", model: "", technology: "" }] })[0].rows[0].slice(0, 3)) === JSON.stringify(["Battery", "76% charged", "Charging"]) && groups({ batteries: [{ name: "BAT1" }] })[0].rows[0][1] === "BAT1" && groups({ chassis: "desktop" })[0].rows[0].slice(0, 2).join("=") === "Computer=Desktop");
ok("0257: a short last word stays with the one before it", keep("Lenovo ThinkPad X1 Carbon Gen 10") === "Lenovo ThinkPad X1 Carbon Gen\u00a010" && keep("Intel Iris Xe Graphics") === "Intel Iris Xe Graphics" && keep("0.1.0-alpha.2 · Quickshell 0.3.2") === "0.1.0-alpha.2 · Quickshell\u00a00.3.2" && keep("") === "");
const ht = text(hy).split("\n");
ok("0257: every item is copied", ht.indexOf("Kind: Laptop") > 0 && ht.indexOf("Processor: Intel Core i5-1145G7, 4 cores, 8 threads") > 0 && ht.indexOf("Graphics: Intel Iris Xe Graphics, driver i915, shows eDP-1, boot display") > 0 && ht.indexOf("Graphics: NVIDIA GeForce RTX 3050 Mobile, driver nvidia, 4 GB own memory, shows DP-1") > 0 && ht.indexOf("Display: eDP-1 2880x1920 @ 120 Hz, scale 2, BOE NE135, built-in, 13.5 in") > 0 && ht.indexOf("Display: DP-1 3840x2160 @ 60 Hz, scale 1.5, Dell U2723QE, 27.2 in") > 0 && ht.indexOf("Battery: BAT0, health 86%, 212 cycles, 76% charged, discharging, SMP 5B10W13975, Li-poly") > 0 && ht.indexOf("Drive: /data 512 GB free of 1 TB") > 0 && text(vm).split("\n").indexOf("Virtual machine: KVM") > 0 && text(vm).indexOf("Kind:") < 0);
ok("0257: what the machine did not say has no row and no group", groups({ kernel: "6.12" }).length === 1 && groups({ kernel: "6.12" })[0].rows.length === 1 && groups({}).length === 0 && groups(null).length === 0 && JSON.stringify(groups(f)).indexOf("nknown") < 0);
const gl = glance(f);
ok("0257: memory, disk and running time at a glance", gl.map(x => x[0]).join("|") === "Memory|Disk|Running for" && gl[0][1] === "8 GB" && gl[0][2] === "used of 16 GB" && gl[0][3] === 0.5 && gl[1][2] === "used of 477 GB" && gl[2][1] === "1 h 1 min" && gl[2][2] === "as simurgh");
ok("0257: no figure the machine did not give", glance({ memory_bytes: 4294967296 }).map(x => x.join("/")).join("|") === "Memory/4 GB/installed/-1" && glance({}).length === 0 && uptimeShort(3 * 86400 + 4 * 3600) === "3 d 4 h" && uptimeShort(600) === "10 min");
const t = text(f).split("\n");
ok("0257: the copied text, for a bug report", t[0] === "Simurvan 0.1.0-alpha.2 (testing)" && t[1] === "Build: r1500.g0123abcd, 2026-12-20" && t.indexOf("Display: eDP-1 2880x1920 @ 120 Hz, scale 2, BOE NE135") > 0 && t.indexOf("Display: DP-1 2560x1440 @ 59.94 Hz, scale 1") > 0 && t.indexOf("Memory: 8 GB used of 16 GB") > 0 && t.indexOf("Desktop shell: 0.1.0-alpha.2, Quickshell 0.3.2") > 0 && t.indexOf("Compositor: Hyprland 0.52.1") > 0 && t.indexOf("Packages: 1043") > 0 && t.indexOf("Installed: 2026-12-08") > 0 && t.indexOf("Last update: 2026-12-21") > 0 && t.indexOf("Uptime: 1 hour, 1 minute") > 0 && text(f).indexOf("simurgh") < 0 && t[t.length - 1] === "" && t.every(l => l === "" || /^[^:]+: |^Simurvan /.test(l)));
')
check "ADR 0218: the About page reads its words from About.js" grep -qF 'import "../../services/About.js" as AboutText' "$ROOT/shell/panels/about/AboutPage.qml"
Z=$ROOT/shell/services/TimeZones.js
tally < <(js "$Z" '
const zs = ["Africa/Cairo", "America/Argentina/Buenos_Aires", "America/New_York", "Asia/Tehran", "Europe/Berlin", "Europe/Bern", "UTC"];
ok("0218: a zone by its city", city("Asia/Tehran") === "Tehran" && city("America/Argentina/Buenos_Aires") === "Buenos Aires" && city("UTC") === "UTC" && region("America/Argentina/Buenos_Aires") === "America / Argentina" && region("UTC") === "");
ok("0218: cities that start with it first", search(zs, "ber", 8).join() === "Europe/Berlin,Europe/Bern" && search(zs, "asia", 8).join() === "Asia/Tehran");
ok("0218: spaces find underscores", search(zs, "new york", 8).join() === "America/New_York" && search(zs, "buenos ai", 8).join() === "America/Argentina/Buenos_Aires");
ok("0218: nothing typed, the zone in use and its region", search(zs, "", 3, "Europe/Bern").join() === "Europe/Bern,Europe/Berlin" && search(zs, "", 3, "UTC").join() === "UTC" && search(zs, "", 3, "").length === 0);
ok("0218: never more than asked", search(zs, "e", 2).length === 2 && search(zs, "zzz", 8).length === 0 && search(null, "x", 8).length === 0);
')
# Default apps (ADR 0259): what one `simurvan defaults list --json` or
# `set` call ended with, read in one place for both.
tally < <(js "$ROOT/shell/services/DefaultsList.js" '
const good = readList(0, "[{\"kind\":\"browser\"}]", "");
ok("defaults: a list read is its rows, nothing failed", Array.isArray(good.rows) && good.rows.length === 1 && good.failed === "");
const bad = readList(0, "not json", "");
ok("defaults: an answer that is not a list is a failure, never rows", bad.rows === null && bad.failed !== "");
ok("defaults: a list that is not an array is a failure", readList(0, "{}", "").failed !== "");
const err = readList(1, "", "error: cannot read /usr/share/applications\n");
ok("defaults: a call that failed says its own words", err.rows === null && err.failed === "cannot read /usr/share/applications");
const stopped = readList(15, "[]", "");
ok("defaults: a call stopped or failed without words is a failure, its output ignored", stopped.rows === null && stopped.failed !== "");
ok("defaults: a choice that failed says its words", errorWords("error: x is not installed\n", "fallback") === "x is not installed");
ok("defaults: and without words, the fallback", errorWords("  ", "The choice could not be kept") === "The choice could not be kept");
')
check "ADR 0259: Default apps reads its calls through DefaultsList.js" grep -qF 'import "DefaultsList.js" as DefaultsList' "$ROOT/shell/services/Defaults.qml"
check "ADR 0218: the Time zone page reads its search from TimeZones.js" grep -qF 'import "../../services/TimeZones.js" as Zones' "$ROOT/shell/panels/time/TimePage.qml"


# ---- ADR 0271: the Wi-Fi graph, real speeds, kept while the panel is shut
T=$ROOT/shell/services/Traffic.js
tally < <(js "$T" '
let c = empty();
c = step(c, "1000", 10000);
ok("0294: the speed in true digits", mbit(93.4) === "93" && mbit(4.24) === "4.2" && mbit(0) === "0" && mbit(undefined) === "0" && speedWords(93.4, 41.6) === "↓93 ↑42" && speedWords(4.2, 0.8) === "↓4.2 ↑0.8");
ok("0294: while measuring, the way the bytes move now", liveSpeed(5e6, 1e5) === "↓40" && liveSpeed(1e5, 2.5e6) === "↑20" && liveSpeed(0, 0) === "↓0" && liveSpeed(undefined, undefined) === "↓0");
ok("0271: the first reading draws nothing", c.history.length === 0 && c.last === 1000);
c = step(c, "3000", 11000);
ok("0271: bytes over one second", c.history.length === 1 && c.history[0] === 2000);
c = step(c, "6000", 12500);
ok("0271: over the real time between reads, not one tick", c.history[1] === 2000);
const s = step(c, "999999", 20500);
ok("0271: a gap over 3 s is a null for each second missed, no speed, and starts over",
   s.history.length === 9 && s.history.slice(2).every(v => v === null) && s.last === 999999 && s.at === 20500);
const s2 = step(s, "1000999", 21500);
ok("0271: after the gap the next reading draws again", s2.history.length === 10 && s2.history[9] === 1000);
const slept = step(c, "999999", 12500 + 120000);
ok("0271: after a sleep longer than the window nothing before it is left", slept.history.length === 40 && slept.history.every(v => v === null));
const W = (name, connected) => ({ name, connected });
ok("0271: the connected Wi-Fi interface NetworkManager knows", pickDevice([W("wlan0", true)], "") === "wlan0");
ok("0271: a second adapter connected while the first is not", pickDevice([W("wlan0", false), W("wlan1", true)], "wlan1") === "wlan1" && pickDevice([W("wlan0", false), W("wlan1", true)], "") === "wlan1");
ok("0271: of two connected, the one the link names", pickDevice([W("wlan0", true), W("wlan1", true)], "wlan1") === "wlan1" && pickDevice([W("wlan0", true), W("wlan1", true)], "") === "wlan0");
ok("0271: known but none connected is none, whatever the link once said", pickDevice([W("wlan0", false)], "wlan0") === "");
ok("0271: the interface the link names only where NetworkManager knows no Wi-Fi device", pickDevice([], "wlan0") === "wlan0" && pickDevice([], "") === "");
ok("0271: the newest speed is 0 when the newest second was not measured", latest(slept.history) === 0 && latest(s2.history) === 1000 && latest([]) === 0);
const r = step(c, "10", 13500);
ok("0271: a counter that went back is one null, the interval nobody measured, and starts over",
   r.history.length === 3 && r.history[2] === null && r.last === 10);
const r2 = step(r, "2010", 14500);
ok("0271: after a reset the next reading draws again, after the break", r2.history.length === 4 && r2.history[3] === 2000 && r2.history[2] === null);
const q = step(c, "7000", 12550);
ok("0271: a reading too soon draws nothing", q.history.length === 2);
ok("0271: an empty or broken reading changes nothing", step(c, "", 13500) === c && step(c, "x", 13500) === c);
let k = empty();
for (let i = 0; i < 60; i++) k = step(k, String(i * 100), 1000 * i);
ok("0271: the last 40 readings", k.history.length === 40 && k.history.every(v => v === 100));
const before = c.history.slice();
step(c, "9000", 13500);
ok("0271: the input is not changed", JSON.stringify(c.history) === JSON.stringify(before));
')
N=$ROOT/shell/services/Net.qml
check "ADR 0271: the traffic is read while Wi-Fi is connected, panel open or not" grep -qF 'running: root.device !== ""' "$N"
check "ADR 0271: opening the panel does not start the graph over" bash -c '! sed -n "/onWatchingChanged/,/^    }/p" "$1" | grep -q "downHistory = \[\]"' _ "$N"
check "ADR 0271: only a new interface starts it over" grep -qF 'onDeviceChanged: clearTraffic()' "$N"
check "ADR 0271: each reading goes through Traffic.step" grep -qF 'Traffic.step({ history: root.downHistory, last: root.lastRx, at: root.lastRxAt }, file.text(), now)' "$N"
check "ADR 0271: the shell reads it from the start" grep -qF '        Net.device;' "$ROOT/shell/shell.qml"
check "ADR 0271: the interface is Traffic.pickDevice over the Wi-Fi devices" grep -qF 'readonly property string device: Traffic.pickDevice(wifiDevices, link && link.device ? link.device : "")' "$N"
check "ADR 0271: every Wi-Fi device NetworkManager knows" grep -qF 'Networking.devices.values.filter(d => d.type === DeviceType.Wifi)' "$N"
# ADR 0289: the Wi-Fi graph is gone; the readings still skip a second nobody measured (Traffic.js).
check "ADR 0271: the rates read the newest measured speed" grep -qF 'readonly property real down: Traffic.latest(downHistory)' "$N"
check "ADR 0271: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0271-the-wifi-graph-keeps-its-history.md" ]] && grep -qF "0271-the-wifi-graph-keeps-its-history.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0282: the bar on any edge, its cells in any order
BO=$ROOT/shell/services/BarOrder.js
js "$BO" '
const d = normalize(null);
ok("0282: the shipped order: the work at the start, the time in the middle, the machine at the end", d.start[0] === "launcher" && d.start[1] === "workspaces" && d.center.join() === "clock" && d.end[d.end.length - 1] === "updates" && d.end.indexOf("wifi") === d.end.indexOf("bluetooth") + 1);
ok("0282: every cell is in the shipped order once (ADR 0341: the shelf mark)", [].concat(d.start, d.center, d.end).length === 23 && new Set([].concat(d.start, d.center, d.end)).size === 23);
const saved = { start: ["clock", "launcher", "nope", "launcher"], center: ["workspaces"], end: ["battery", "wifi"] };
const n = normalize(saved);
ok("0282: a saved order keeps its places", n.start[0] === "clock" && n.start[1] === "launcher" && n.center[0] === "workspaces" && n.end[0] === "battery" && n.end.indexOf("battery") < n.end.indexOf("wifi"));
ok("0282: an unknown cell or a second copy in a save is dropped", n.start.indexOf("nope") < 0 && n.start.filter(x => x === "launcher").length === 1);
ok("0282: a cell the save does not name goes to its own zone, by its neighbour", n.end.indexOf("sound") >= 0 && n.end.indexOf("updates") === n.end.length - 1 && n.start.indexOf("project") >= 0);
ok("0282: nothing lost or doubled after a save", [].concat(n.start, n.center, n.end).length === 23);
ok("0282: a broken save is the shipped order", same(normalize({ start: 3, center: null }), d) && same(normalize("x"), d));
const m1 = move(d, "wifi", "end", "sound");
ok("0282: Wi-Fi before Sound", m1.end.indexOf("wifi") === m1.end.indexOf("sound") - 1 && m1.end.length === d.end.length);
ok("0282: a move leaves the order it was given alone", d.end.indexOf("wifi") === d.end.indexOf("bluetooth") + 1);
const m2 = move(d, "clock", "start", "");
ok("0282: the clock to the start: the centre is empty, the clock last at the start", m2.center.length === 0 && m2.start[m2.start.length - 1] === "clock");
const m3 = move(d, "workspaces", "center", "clock");
ok("0282: the workspaces to the middle, before the clock", m3.center.join() === "workspaces,clock" && m3.start.indexOf("workspaces") < 0);
ok("0282: a move onto itself or to no zone changes nothing", same(move(d, "wifi", "end", "wifi"), d) && same(move(d, "wifi", "middle", ""), d) && same(move(d, "ghost", "end", ""), d));
const cells = [
  { id: "launcher", zone: "start", start: 0, end: 34 },
  { id: "workspaces", zone: "start", start: 34, end: 160 },
  { id: "clock", zone: "center", start: 880, end: 1040 },
  { id: "display", zone: "end", start: 1800, end: 1840 },
  { id: "wifi", zone: "end", start: 1840, end: 1880 }];
const s1 = slotAt(cells, { start: 0, center: 960, end: 1920 }, 1838);
ok("0282: dropped by the line between Display and Wi-Fi: before Wi-Fi", s1.zone === "end" && s1.before === "wifi");
const s2 = slotAt(cells, { start: 0, center: 960, end: 1920 }, 1900);
ok("0282: dropped past the last cell: at the end", s2.zone === "end" && s2.before === "");
const s3 = slotAt(cells, { start: 0, center: 960, end: 1920 }, 170);
ok("0282: dropped after the workspaces: the end of the start", s3.zone === "start" && s3.before === "");
const s4 = slotAt(cells.filter(c => c.zone !== "center"), { start: 0, center: 960, end: 1920 }, 950);
ok("0282: an empty middle takes a cell dropped there", s4.zone === "center" && s4.before === "");
const L1 = layout(d, { launcher: 34, workspaces: 126, clock: 160, wifi: 40, battery: 40 }, 1920, 0);
ok("0282: laid out: the start from 0, the end up to the end, the clock in the middle", L1.overflow === 0 && L1.places.launcher.start === 0 && L1.places.workspaces.start === 34 && L1.places.battery.start === 1880 && L1.places.wifi.start === 1840 && L1.places.clock.start === 880);
ok("0282: a hidden cell takes no place", L1.places.media === undefined && L1.places.sound === undefined);
const L2 = layout(d, { launcher: 300, clock: 300, wifi: 300 }, 700, 0);
ok("0282: more than fits: the zones one after another, never on top of each other", L2.overflow === 200 && L2.places.launcher.start === 0 && L2.places.clock.start === 300 && L2.places.wifi.start === 600);
const L3 = layout(d, { launcher: 300, clock: 300, wifi: 300 }, 700, 500);
ok("0282: scrolled, but never past the last cell", L3.places.launcher.start === -200 && L3.places.wifi.start === 400);
const L4 = layout(d, { launcher: 300, clock: 100, wifi: 300 }, 800, 0);
ok("0282: a centre that would overlap moves aside", L4.places.clock.start >= 300 && L4.places.clock.start + 100 <= 500);
ok("0282: the nearest edge takes the bar", edgeAt(960, 1070, 1920, 1080) === "bottom" && edgeAt(960, 5, 1920, 1080) === "top" && edgeAt(4, 540, 1920, 1080) === "left" && edgeAt(1915, 540, 1920, 1080) === "right");
' | tally
B=$ROOT/shell/bar/Bar.qml
check "0282: the bar's cells are made once, from the shipped list, and placed by order" grep -qF 'model: [].concat(BarOrder.defaults.start, BarOrder.defaults.center, BarOrder.defaults.end)' "$B"
check "0282: every id in the order has a kind" bash -c 'for id in $(node -e "const fs=require(\"fs\");const s=fs.readFileSync(process.argv[1],\"utf8\").replace(/^\.pragma library\s*$/m,\"\");const vm=require(\"vm\");const c={};vm.createContext(c);vm.runInContext(s+\";this.all=[].concat(defaults.start,defaults.center,defaults.end)\",c);console.log(c.all.join(\" \"))" "$2"); do grep -qE "^        $id: [a-z]+Kind,?$" "$1" || { echo "no kind: $id"; exit 1; }; done' _ "$B" "$BO"
check "0282: a cell is moved by dragging it along the bar, past the drag distance" bash -c 'grep -qF "onActiveChanged: active ? win.lift(slot.cellId, centroid.scenePosition) : win.drop()" "$1" && grep -qF "xAxis.enabled: !win.vertical" "$1"' _ "$B"
check "0282: the others make room while it moves, so where it lands is seen" bash -c 'grep -qF "slots[id].moveTo(at[id].start, win.sliding);" "$1" && grep -qF "cellDrag.order = next;" "$1" && grep -qF "visible: win.cellDrag.cell !== \"\"" "$1"' _ "$B"
check "0282: the order and the edge are kept together" grep -qF 'barStore.setText(JSON.stringify({ edge: root.barEdge, order: root.barOrder }) + "\n");' "$ROOT/shell/services/Ui.qml"
# Inside a cell the grid centres each piece; only the key hints' row and a
# workspace square's own row centre themselves.
check "0282: a cell reads its content as a column on a side" bash -c 'grep -qF "rows: root.vertical ? -1 : 1" "$1" && ! grep -qF "anchors.verticalCenter: parent.verticalCenter" "$2" && [[ $(grep -c "anchors.verticalCenter: parent.verticalCenter" "$3") == 3 ]]' _ "$ROOT/shell/components/BarCell.qml" "$ROOT/shell/bar/BluetoothCell.qml" "$B"
check "0282: the menu moves the bar to any edge and puts the icons back" bash -c 'for a in barleft barright barorder; do grep -qF "\"id\": \"shell:$a\"" "$1" && grep -qF "name === \"$a\"" "$2" || exit 1; done' _ "$ROOT/system/usr/share/simurvan/actions.json" "$ROOT/shell/services/Menu.qml"
check "0282: a moved cell tells its panel where it is now" bash -c 'grep -qF "onFinished: slot.report()" "$1" && grep -qF "if (c) Qt.callLater(c.report);" "$1"' _ "$B"
check "0282: cells move in bar mode too, where the cells shown only then are" bash -c '! grep -qF "enabled: !win.keyed && !barDrag.active" "$1" && grep -qF "enabled: !barDrag.active" "$1"' _ "$B"
check "0282: a bar with more than fits scrolls with the wheel" bash -c 'grep -qF "enabled: win.overflow > 0" "$1" && grep -qF "BarOrder.layout(order, sizes" "$1"' _ "$B"
check "0282: a trial order while carrying a cell never moves the scroll" bash -c '[[ $(grep -c "places(Ui.barOrder, true)" "$1") == 1 && $(grep -cE "places\((rest|next)\)" "$1") == 2 ]] && grep -qF "if (real) {" "$1"' _ "$B"
check "0282: cells slide on the render thread" bash -c 'grep -qF "XAnimator { id: slideX; target: slot" "$1" && ! grep -qE "NumberAnimation|Behavior on" "$1"' _ "$B"
check "ADR 0282: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0282-the-bar-on-any-edge-its-cells-in-any-order.md" ]] && grep -qF "0282-the-bar-on-any-edge-its-cells-in-any-order.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0306: a result that is a setting is the setting itself
tally < <(js "$M" '
const want = { "panel:display": "slider", "panel:sound": "slider", "panel:wifi": "toggle", "panel:bluetooth": "toggle", "toggle:dnd": "toggle", "toggle:night": "toggle", "toggle:awake": "toggle", "toggle:mic": "toggle", "shell:powermode": "choice" };
ok("0306: brightness, volume, the switches and the power mode are controls", Object.keys(want).every(id => controlOf(id) !== null && controlOf(id).kind === want[id] && controlOf(id).label !== ""));
ok("0306: anything else is a plain row", controlOf("app:firefox") === null && controlOf("power:lock") === null && controlOf("panel:battery") === null && controlOf("") === null && controlOf(undefined) === null);
const sl = controlOf("panel:display"), sw = controlOf("panel:wifi"), ch = controlOf("shell:powermode");
const P = ["power-saver", "balanced", "performance"];
ok("0306: a slider steps by 5 points, held inside its range", controlStep(sl, 0.62, 1) === 0.67 && controlStep(sl, 0.62, -1) === 0.57 && controlStep(sl, 0.98, 1) === 1 && controlStep(controlOf("panel:sound"), 0.03, -1) === 0);
ok("0306 (Greptile): brightness stops at the backlight floor of 5%, never a value the screen will not take", sl.min === 5 && controlStep(sl, 0.07, -1) === 0.05 && controlStep(sl, 0.05, -1) === 0.05 && controlStep(sl, 0.03, 1) === 0.08 && controlOf("panel:sound").min === 0);
ok("0306 (Greptile): a choice steps only among the options this machine has", controlStep(ch, "balanced", 1, ["power-saver", "balanced"]) === null && controlStep(ch, "power-saver", 1, ["power-saver", "balanced"]) === "balanced");
const PAGES = ["wifi", "bluetooth", "sound", "display", "battery", "calendar", "power", "keys", "project", "keyboard", "media", "notifications", "updates", "about", "time", "firmware"];
ok("0306 (Greptile): each setting names the panel Shift+Enter opens, a real panel or none", Object.keys(want).every(id => controlOf(id).panel === null || PAGES.indexOf(controlOf(id).panel) >= 0) && controlOf("toggle:night").panel === "display" && controlOf("toggle:dnd").panel === "notifications" && controlOf("toggle:mic").panel === "sound" && controlOf("toggle:awake").panel === null);
ok("0306: a slider steps from its whole points", controlStep(sl, 0.333, 1) === 0.38 && controlStep(sl, 0.333, -1) === 0.28);
ok("0306: a choice steps one option, never round the end", controlStep(ch, "balanced", 1, P) === "performance" && controlStep(ch, "balanced", -1, P) === "power-saver" && controlStep(ch, "performance", 1, P) === null && controlStep(ch, "power-saver", -1, P) === null);
ok("0306: no value, no step", controlStep(sl, null, 1) === null && controlStep(ch, null, 1, P) === null && controlStep(sw, true, 1) === null);
const C = (c, o) => controlKey(Object.assign({ control: c, name: "", shift: false, zone: "search", caretAtEnd: true, rtl: false }, o));
ok("0306: Left and Right move a slider or a choice found", C(sl, { name: "right" }).step === 1 && C(sl, { name: "left" }).step === -1 && C(ch, { name: "right" }).step === 1 && C(ch, { name: "left", zone: "body", caretAtEnd: false }).step === -1);
ok("0306: in the search field they edit the words unless the caret is at the end", C(sl, { name: "left", caretAtEnd: false }) === null && C(sl, { name: "right", caretAtEnd: false }) === null);
ok("0306 (Greptile): Shift with Left or Right selects text in the search field and steps nothing, anywhere", C(sl, { name: "left", shift: true }) === null && C(sl, { name: "right", shift: true }) === null && C(ch, { name: "left", shift: true }) === null && C(sl, { name: "right", shift: true, zone: "body" }) === null);
ok("0306 (Greptile): with words selected in the search field, Left and Right edit the selection", C(sl, { name: "left", selected: true }) === null && C(ch, { name: "right", selected: true }) === null && C(sl, { name: "right", selected: true, zone: "body" }).step === 1);
ok("0306: a slider reads left to right in a right-to-left menu; a choice as drawn", C(sl, { name: "right", rtl: true }).step === 1 && C(ch, { name: "right", rtl: true }).step === -1 && C(ch, { name: "left", rtl: true }).step === 1);
ok("0306: Enter on a switch flips it; on a slider or a choice it opens the panel", C(sw, { name: "enter" }).flip === true && C(sl, { name: "enter" }) === null && C(ch, { name: "enter" }) === null);
ok("0306: Shift+Enter opens the panel of a setting found, never flips it", C(sw, { name: "enter", shift: true }).open === "wifi" && C(sl, { name: "enter", shift: true }).open === "display" && C(controlOf("toggle:dnd"), { name: "enter", shift: true }).open === "notifications");
ok("0306 (Greptile): Shift+Enter on a setting with no panel does nothing, never flips it", C(controlOf("toggle:awake"), { name: "enter", shift: true }).open === undefined && C(controlOf("toggle:awake"), { name: "enter", shift: true }).flip === undefined);
ok("0306: Space flips a switch on the rows; in the search field it types", C(sw, { name: "space", zone: "body" }).flip === true && C(sw, { name: "space" }) === null && C(sl, { name: "space", zone: "body" }) === null);
ok("0306: a switch takes no Left or Right; a plain row takes nothing", C(sw, { name: "left" }) === null && C(null, { name: "right" }) === null && C(null, { name: "enter" }) === null);
ok("0306 (Greptile): a control is offered only where the machine has it: no Wi-Fi device, no Wi-Fi switch", controlAvailable(sw, { wifi: null }) === false && controlAvailable(sw, { wifi: { enabled: false } }) === true && controlAvailable(sl, { level: null }) === false && controlAvailable(sl, { level: 0.4 }) === true && controlAvailable(ch, { chosen: undefined }) === false && controlAvailable(ch, { chosen: "balanced" }) === true && controlAvailable(controlOf("panel:bluetooth"), { adapter: null }) === false && controlAvailable(controlOf("panel:bluetooth"), { adapter: {} }) === true && controlAvailable(controlOf("toggle:mic"), { mic: false }) === false && controlAvailable(controlOf("toggle:night"), {}) === true && controlAvailable(null, {}) === false);
ok("0306 (Greptile): a tap on the control of a row works the control only, never the action of the row", rowTapActs(true, 10, 10, 42, 32) === false && rowTapActs(true, -4, 10, 42, 32) === true && rowTapActs(true, 10, 40, 42, 32) === true && rowTapActs(false, 10, 10, 42, 32) === true);
ok("0306: the Keys panel lists the keys of a setting found", ["A setting found: move it", "A switch found: on or off", "A setting found: its panel"].every(t => keys.some(k => k.title === t)));
')
LC=$ROOT/shell/components/ResultControl.qml
check "0306: the row shows the control the entry is, only while searching" bash -c 'grep -qF "control: win.searching && !row.isSum && !row.header ? MenuText.controlOf(row.modelData.id) : null" "$1" && grep -qF "visible: !chord.visible && !live.visible" "$1"' _ "$LA"
check "0306: the menu asks controlKey before the walk between its places" bash -c 'a=$(grep -n "MenuText.controlKey(" "$1" | head -1 | cut -d: -f1); b=$(grep -n "MenuText.keyOwner(" "$1" | tail -1 | cut -d: -f1); [[ -n $a && -n $b && $a -lt $b ]]' _ "$LA"
check "0306: values come from the live services, one place for the row and the keys" bash -c 'grep -qF "pragma Singleton" "$1" && grep -qF "PwObjectTracker" "$1" && grep -qF "LiveSettings.level(" "$2" && grep -qF "LiveSettings.step(" "$3" && ! grep -qE "Process|execDetached" "$1" "$2"' _ "$ROOT/shell/services/LiveSettings.qml" "$LC" "$LA"
check "0306: a slider and its figures read left to right in a right-to-left menu" bash -c 'grep -A4 "visible: root.kind === \"slider\"" "$1" | grep -qF "LayoutMirroring.enabled: false"' _ "$LC"
check "0306: each control names itself for a screen reader" bash -c 'grep -qF "Accessible.name: root.control ? root.control.label" "$1" && grep -qF "label: root.control ? root.control.label" "$1"' _ "$LC"
check "0306: a Power mode entry, with the Battery panel behind it" bash -c 'grep -qF "\"id\": \"shell:powermode\"" "$1"' _ "$ROOT/system/usr/share/simurvan/actions.json" "$LC"
check "0306 (Greptile): Shift+Enter opens the panel by name, never through the entry's own action" bash -c 'grep -qF "win.openPanel(does.open)" "$1" && ! grep -qF "win.enter(found)" "$1"' _ "$LA"
check "0306 (Greptile): the brightness floor is the backlight's own" bash -c 'grep -qF "pub const FLOOR: u8 = 5;" "$1" && grep -qF "what: \"brightness\", label: \"Brightness\", min: 5" "$2" && grep -qF "Math.max(MenuText.controlOf(\"panel:display\").min, Math.round(c * 100))" "$3"' _ "$ROOT/crates/simurvan-status/src/backlight.rs" "$M" "$ROOT/shell/services/LiveSettings.qml"
check "0306 (Greptile): the power modes offered are the ones this machine has, as on the Battery panel" bash -c 'grep -qF "Battery.modeOptions(Status.hasPerformance)" "$1" && grep -qF "options: LiveSettings.profiles" "$2" && ! grep -qF "Format.profiles" "$1"' _ "$ROOT/shell/services/LiveSettings.qml" "$LC"
check "0306 (Greptile): moving the volume unmutes it, and the speaker icon mutes, as on the Sound tile" bash -c 'grep -qF "root.sink.audio.muted = false;" "$1" && grep -qF "onIconPressed: LiveSettings.toggleMute(root.what)" "$2"' _ "$ROOT/shell/services/LiveSettings.qml" "$LC"
check "ADR 0306: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0306-a-setting-found-is-the-setting.md" ]] && grep -qF "0306-a-setting-found-is-the-setting.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0311: a setting in plain words, read by a fixed grammar
tally < <(js "$M" '
const ALL = { has: ["panel:display", "panel:sound", "panel:wifi", "panel:bluetooth", "toggle:dnd", "toggle:night", "toggle:awake", "toggle:mic", "shell:powermode"], modes: [{ id: "power-saver", label: "Saver" }, { id: "balanced", label: "Balanced" }] };
const T = (t, f) => { const c = command(t, f || ALL); return c ? c.title : null; };
const O = (t, f) => { const c = command(t, f || ALL); return c ? JSON.stringify(c.op) : null; };
ok("0311: a level in words", T("brightness 40") === "Brightness to 40%" && O("brightness 40") === JSON.stringify({ level: 0.4 }) && T("Volume 75%") === "Volume to 75%" && T("set the brightness to 40 %") === "Brightness to 40%");
ok("0311: the number first, or in Persian digits, reads the same", T("40 brightness") === "Brightness to 40%" && T("\u06F4\u06F0 brightness") === "Brightness to 40%" && T("brightness \u0664\u0660") === "Brightness to 40%");
ok("0311: the brightness never goes under its floor, and the row says so", T("brightness 0") === "Brightness to 5%, the lowest" && O("brightness 0") === JSON.stringify({ level: 0.05 }) && T("brightness min") === "Brightness to 5%" && T("volume 0") === "Volume to 0%");
ok("0311: a number over 100 is no command", T("brightness 400") === null && T("volume 101") === null && T("volume 100") === "Volume to 100%");
ok("0311: up and down move 10 points", O("volume up") === JSON.stringify({ by: 1 }) && O("turn the brightness down") === JSON.stringify({ by: -1 }));
ok("0311: a switch set on or off, in any order, hyphen or not", T("wifi off") === "Wi-Fi off" && T("turn off wi-fi") === "Wi-Fi off" && T("Wi-Fi ON") === "Wi-Fi on" && T("bluetooth on") === "Bluetooth on" && T("night light on") === "Night light on" && T("do not disturb on") === "Do not disturb on" && T("keep awake off") === "Keep awake off");
ok("0311: the longest name wins: night light, not night and a stray word", O("night light off") === JSON.stringify({ on: false }) && command("night light off", ALL).id === "toggle:night");
ok("0311: the microphone switch is its mute: mic off mutes it", O("mic off") === JSON.stringify({ on: true }) && O("mute the mic") === JSON.stringify({ on: true }) && O("microphone on") === JSON.stringify({ on: false }) && T("unmute mic") === "Unmute the microphone");
ok("0311: mute and unmute alone are the volume; sound off mutes it", O("mute") === JSON.stringify({ mute: true }) && O("unmute") === JSON.stringify({ mute: false }) && O("sound off") === JSON.stringify({ mute: true }) && command("mute", ALL).id === "panel:sound");
ok("0311: a power mode by its name, only one this machine offers", T("power saver") === "Power mode: Saver" && T("power mode balanced") === "Power mode: Balanced" && T("power performance") === null);
ok("0311: a value alone is a search, never a command, except mute and power saver", T("balanced") === null && T("performance") === null && T("40") === null && T("on") === null && T("up") === null);
ok("0311: a name alone, or anything else in the words, is a search", ["firefox", "brightness", "wifi", "brightness 40 wifi", "brightness 40 40", "wifi off now", "% brightness 40", "brightness % 40", "set", "", "   "].every(t => T(t) === null));
ok("0311: a value the setting does not take is no command", T("brightness on") === null && T("wifi 40") === null && T("night up") === null && T("mic 40") === null && T("power 40") === null);
ok("0311: a setting this machine does not have is no command", T("wifi off", { has: ["panel:display"], modes: [] }) === null && T("brightness 40", { has: ["panel:display"], modes: [] }) === "Brightness to 40%" && T("mute", { has: [], modes: [] }) === null && T("power saver", { has: ["shell:powermode"], modes: [] }) === null && command("wifi off", null) === null && command("wifi off", undefined) === null);
ok("0311: a long line is no command, and costs nothing to read", T("set the brightness to 40 % now please") === null);
const b = command("brightness down", ALL), v = command("volume up", ALL);
ok("0311: up and down from where the setting is, held inside its range", commandLevel(v, 0.65) === 0.75 && commandLevel(v, 0.95) === 1 && commandLevel(b, 0.12) === 0.05 && commandLevel(b, 0.333) === 0.23 && commandLevel(v, null) === null && commandLevel(command("brightness 40", ALL), 0.9) === 0.4 && commandLevel(command("wifi off", ALL), 0.5) === null);
ok("0311: the row says what the setting is now", commandNow(command("brightness 40", ALL), { level: 0.65 }) === "now 65%" && commandNow(command("wifi off", ALL), { on: true }) === "now on" && commandNow(command("mic off", ALL), { on: false }) === "now on" && commandNow(command("mute", ALL), { muted: true }) === "now muted" && commandNow(command("power saver", ALL), { mode: "Balanced" }) === "now Balanced" && commandNow(command("brightness 40", ALL), { level: null }) === "");
ok("0311 (Greptile): a sign is kept: a negative number is no command, never its positive", ["volume -100", "brightness -5", "volume - 40", "volume -40%", "brightness 40-", "wifi -off"].every(t => T(t) === null) && T("wi-fi off") === "Wi-Fi off" && T("wi_fi off") === "Wi-Fi off" && T("night-light on") === "Night light on");
ok("0311 (Greptile): a switch is written the value said, also before the system has said its state", commandWrite({ on: false }, null) === false && commandWrite({ on: true }, null) === true && commandWrite({ on: false }, false) === null && commandWrite({ on: true }, false) === true && commandWrite({ on: false }, true) === false && commandWrite({ level: 0.4 }, true) === null);
ok("0311: a command row is no entry found", found([{ kind: "Command" }, { kind: "Calc" }, { kind: "Panel" }]) === 1);
')
check "0311: the menu puts a command first and Enter does it, through the live settings" bash -c 'grep -qF "MenuText.command(text, LiveSettings.facts())" "$1" && grep -qF "LiveSettings.apply(it.command);" "$1" && grep -qF "kind: \"Command\"" "$1"' _ "$LA"
check "0311: a switch is set to what was said by its own setter, never flipped blind" bash -c 'grep -qF "MenuText.commandWrite(op, state(c.what))" "$1" && grep -qF "Status.setDnd(value);" "$1" && grep -qF "Status.setWifi(value);" "$1" && grep -qF "root.adapter.enabled = value;" "$1" && grep -qF "root.sink.audio.muted = op.mute;" "$1" && grep -qF "MenuText.commandLevel(cmd, level(c.what))" "$1" && ! grep -qE "Process|execDetached" "$1" && ! sed -n "/function apply(cmd)/,/^    }/p" "$1" | grep -qE "flip\\(|toggleMute\\("' _ "$ROOT/shell/services/LiveSettings.qml"
check "0311: a command row names itself for a screen reader" grep -qF 'isCommand ? modelData.title + ", Enter does it"' "$LA"
check "ADR 0311: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0311-a-setting-in-plain-words.md" ]] && grep -qF "0311-a-setting-in-plain-words.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0338: what the Updates panel says about an update
UL=$ROOT/shell/services/UpdateLogic.js
tally < <(js "$UL" '
ok("0338: a progress line is read, anything else is not", progressOf("simurvan-progress {\"step\":\"download\",\"done\":5,\"total\":9}").done === 5 && progressOf(":: Starting full system upgrade...") === null && progressOf("simurvan-progress not json") === null && progressOf("simurvan-progress {\"done\":1}") === null && progressOf(null) === null);
ok("0338: sizes as people read them", bytes(0) === "" && bytes(500) === "1 KB" && bytes(740 * 1024) === "740 KB" && bytes(8.4 * 1048576) === "8.4 MB" && bytes(184 * 1048576) === "184 MB" && bytes(1.25 * 1073741824) === "1.3 GB");
ok("0338: how far a step is, held between 0 and 1", fraction(84, 184) > 0.45 && fraction(84, 184) < 0.46 && fraction(5, 0) === 0 && fraction(9, 3) === 1 && fraction(-1, 3) === 0);
ok("0338: each step by name", stepTitle("download") === "Downloading" && stepTitle("install") === "Installing" && stepTitle("snapshot") === "Taking a snapshot" && stepTitle("check") === "Checking the new system" && stepTitle("sync") === "Checking the package lists" && stepTitle("") === "Starting");
ok("0338: how far, in the step own unit", stepCount("download", 84 * 1048576, 184 * 1048576) === "84 MB of 184 MB" && stepCount("download", 0, 1048576) === "0 of 1.0 MB" && stepCount("install", 7, 12) === "7 of 12" && stepCount("install", 14, 12) === "12 of 12" && stepCount("snapshot", 0, 0) === "" && stepCount("download", 3, 0) === "");
ok("0338: the steps in order", stepIndex("sync") === 0 && stepIndex("download") === 1 && stepIndex("check") === 4 && stepIndex("") === -1);
ok("0338: a restart said for what needs one, nothing for anything else", rebootLine("kernel").indexOf("kernel") >= 0 && rebootLine("microcode").indexOf("microcode") >= 0 && rebootLine("graphics").indexOf("graphics") >= 0 && rebootLine("") === "" && rebootLine(null) === "");
ok("0338: what changes, in a word or the short versions", change({ added: true }) === "new" && change({ dropped: true }) === "leaves" && change({ from: "1:6.18.1.arch1-1", to: "1:6.18.2.arch1-1" }) === "6.18.1 → 6.18.2" && change({ from: "25.2.1-1", to: "25.3.0-2" }) === "25.2.1 → 25.3.0" && change({ name: "odd" }) === "" && change(null) === "");
ok("0338: a package while it runs: waiting, downloading, downloaded, installed", rowState(1048576, 0, false).state === "waiting" && rowState(1048576, 0, false).text === "1.0 MB" && rowState(2 * 1048576, 1048576, false).state === "downloading" && rowState(2 * 1048576, 1048576, false).fraction === 0.5 && rowState(2 * 1048576, 1048576, false).text === "1.0 MB of 2.0 MB" && rowState(10, 10, false).state === "downloaded" && rowState(10, 3, true).state === "installed");
ok("0338: the running list goes in download order, then what leaves", JSON.stringify(runList([{ name: "b", size: 2 }, { name: "a", size: 1 }, { name: "dep", size: 5 }], [{ name: "a", from: "1", to: "2" }, { name: "b" }, { name: "old", dropped: true }]).map(r => r.name)) === JSON.stringify(["b", "a", "dep", "old"]) && runList([{ name: "dep", size: 5 }], []).map(r => r.along)[0] === true && runList([], [{ name: "x" }]).length === 1);
ok("0338: the plan in one line", planLine(184 * 1048576, 0) === "184 MB to download" && planLine(184 * 1048576, 3) === "184 MB to download · 3 new packages come along" && planLine(0, 1) === "1 new package comes along" && planLine(0, 0) === "");
')
UP=$ROOT/shell/panels/updates/UpdatesPage.qml
US=$ROOT/shell/services/Updates.qml
check "0338: the update runs with its progress lines, and the service reads them" bash -c 'grep -qF "[\"pkexec\", \"simurvan\", \"update\", \"-y\", \"--progress\"]" "$1" && grep -qF "if (!root.readProgress(line) && line.trim() !== \"\")" "$1" && grep -qF "const p = Fmt.progressOf(line);" "$1"' _ "$US"
check "0338: a restart only when the update says one is needed; never guessed from its words" bash -c 'grep -qF "if (root.runReboot !== \"\") {" "$1" && ! grep -qF "/reboot|restart/i.test" "$1"' _ "$US"
check "0338/0351: the shell starts again on its new files after the update, never during it (its stale mark, shell-after-update)" bash -c 'grep -qF "staleCheck.restart();" "$1" && grep -qF "[\"/usr/share/simurvan/bin/shell-after-update\"]" "$1" && grep -qF "else if (!root.restart)" "$1"' _ "$US"
check "0338: the panel shows the step, a bar for how far, and the steps" bash -c 'grep -qF "id: progressBlock" "$1" && grep -qF "Fmt.stepTitle(Updates.step)" "$1" && grep -qF "Fmt.fraction(Updates.stepDone, Updates.stepTotal)" "$1" && grep -qF "UpdateSteps {" "$1" && grep -qF "name: \"Snapshot\"" "$2" && grep -qF "Accessible.role: Accessible.ProgressBar" "$1"' _ "$UP" "$ROOT/shell/components/UpdateSteps.qml"
check "0338: Restart now or Later, only when a restart is needed" bash -c 'grep -qF "id: restartCard" "$1" && grep -qF "visible: Updates.restart && !Updates.restartLater && !Updates.updating" "$1" && grep -qF "onClicked: Updates.restartNow()" "$1" && grep -qF "onClicked: Updates.later()" "$1"' _ "$UP"
check "0338: each package with what changes and its size, all of them on asking" bash -c 'grep -qF "Fmt.change(modelData)" "$1" && grep -qF "Fmt.bytes(modelData.size)" "$1" && grep -qF "root.allPackages ? Updates.packages : Updates.packages.slice(0, 8)" "$1" && grep -qF "Fmt.planLine(Updates.download, Updates.also.length)" "$1"' _ "$UP"
UW=$ROOT/shell/bar/UpdateWindow.qml
check "0338: Update now opens the update's own window in the middle of the screen in use" bash -c 'grep -qF "Updates.openWindow();" "$1" && grep -qF "anchors.centerIn: parent" "$2" && grep -qF "Hyprland.focusedMonitor.name === modelData.name" "$2" && grep -qF "UpdateWindow {}" "$3"' _ "$UP" "$UW" "$ROOT/shell/shell.qml"
# changed (ADR 0369): 760 x 580, never past 92 % of the screen's width or
# 80 % of its height; three numbers first, then one row per package.
check "0369: the window is 760 x 580, never past the screen" bash -c 'grep -qF "readonly property var size: Fmt.windowSize(modelData ? modelData.width : 800, modelData ? modelData.height : 800)" "$1" && grep -qF "width: win.size.width" "$1" && grep -qF "height: win.size.height" "$1"' _ "$UW"
check "0338: each package is ticked off as it is installed" bash -c 'grep -qF "Updates.installed[modelData.name] === true" "$1" && grep -qF "done[p.package] = true;" "$2"' _ "$UW" "$US"
check "0338, 0351: the window asks before it updates, and offers a restart only when one is needed (a replaced desktop too)" bash -c 'grep -qF "onClicked: Updates.update()" "$1" && grep -qF "win.phase === \"restart\"" "$1" && grep -qF "Updates.finished ? (Updates.runReboot !== \"\" || (Updates.restart && Updates.rebootWhy === \"desktop\") ? \"restart\" : \"done\")" "$1"' _ "$UW"
# Review on #397: an old run's answer never acts again; a waiting restart
# is kept; the shell restarts only when nothing runs; motion and focus.
check "0338: each run starts with its own done answer, and keeps a waiting restart" bash -c 'grep -qF "root.runReboot = \"\";" "$1" && grep -qF "root.runShell = false;" "$1" && grep -qF "root.runReboot = p.reboot" "$1" && grep -qF "root.rebootWhy = root.runReboot;" "$1" && ! grep -qF "root.rebootWhy = p.reboot" "$1"' _ "$US"
check "0338: the shell restart waits for a check, an update or a roll back" bash -c 'grep -qF "if (root.updating || root.checking || root.rollingBack >= 0)" "$1" && grep -qF "else if (!root.restart)" "$1"' _ "$US"
check "0338: a new install pass ticks only its own; closing a finished run clears its marks" bash -c 'grep -qF "if (p.step === \"install\" && !p.package)
            root.installed = {};" "$1" && grep -qF "if (!(p.step === \"install\" && p.package && root.step === \"check\")) {" "$1" && grep -qF "if (root.finished)
            root.clearMarks();" "$1"' _ "$US"
check "0338: a finished run never ticks what it did not install; an undone one ticks nothing" bash -c '! grep -qF "|| Updates.finished" "$1" && grep -qF "readonly property bool ticked: win.phase !== \"ready\" && Updates.installed[modelData.name] === true" "$1" && grep -qF "if (!root.runDone)
                    root.clearMarks();" "$2" && grep -qF "root.runDone = true;" "$2"' _ "$UW" "$US"
check "0338: the sweeps stop with reduced motion; the focus follows the phase" bash -c 'grep -qF "running: !bar.counted && win.shown && !Theme.reducedMotion" "$1" && grep -qF "onPhaseChanged: if (shown)" "$1" && grep -qF "running: sweep.visible && progressBlock.visible && !Theme.reducedMotion" "$2"' _ "$UW" "$UP"
check "ADR 0338: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0338-an-update-you-can-watch.md" ]] && grep -qF "0338-an-update-you-can-watch.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0369: the update window, larger and clearer (Saman approved the
# renders 2026-12-29), each row with its version change.
tally < <(js "$UL" '
const MB = 1048576;
ok("0369: the window is 760 x 580, never past 92 % of the width or 80 % of the height", JSON.stringify(windowSize(1920, 1080)) === JSON.stringify({ width: 760, height: 580 }) && JSON.stringify(windowSize(800, 600)) === JSON.stringify({ width: 736, height: 480 }));
ok("0369: sizes with a decimal below 100", bytesFine(90.4 * MB) === "90.4 MB" && bytesFine(141 * MB) === "141 MB" && bytesFine(8.1 * MB) === "8.1 MB" && bytesFine(0) === "0 KB" && bytesFine(512 * 1024) === "512 KB" && bytesFine(1.2 * 1024 * MB) === "1.2 GB");
ok("0369: the speed, the size left of the total, packages done of all", speedText(11.6 * MB) === "11.6 MB/s" && speedText(0) === "0 KB/s" && leftOf(386 * MB) === "Left of 386 MB" && leftOf(0) === "Left" && countOf(2, 14) === "2 of 14" && countOf(20, 14) === "14 of 14");
ok("0369: a version change, old to new, short; the whole versions when only the release moved", versions({ from: "6.18.2.arch1-1", to: "6.18.3.arch1-1" }) === "6.18.2 → 6.18.3" && versions({ from: "1.0-1", to: "1.0-2" }) === "1.0-1 → 1.0-2" && versions({ from: "1:2.4-1", to: "1:2.4-3" }) === "2.4-1 → 2.4-3" && versions({ to: "2.1-1" }) === "2.1" && versions({ added: true }) === "new" && versions({ dropped: true, from: "3-1" }) === "leaves" && versions({ name: "x" }) === "" && versions(null) === "");
ok("0369: packages downloaded, counted from the bytes each has", downloadedCount([{ name: "a", size: 10 }, { name: "b", size: 5 }, { name: "c", size: 0 }], { a: 10, b: 3 }) === 1 && downloadedCount([], {}) === 0);
ok("0369: the lit row is the package moving most; none when nothing moved", movingMost({ a: 10, b: 3 }, { a: 12, b: 9 }) === "b" && movingMost({}, { a: 4 }) === "a" && movingMost({ a: 4 }, { a: 4 }) === "" && movingMost({ a: 4 }, {}) === "");
ok("0369: pacman checking and hooks in plain words", installTitle("verify") === "Checking packages" && installTitle("hooks") === "Finishing up" && installTitle("install") === "Installing" && installTitle(undefined) === "Installing");
ok("0369: a lost connection is known by its own words", isOffline("Connection lost — nothing was changed. Update again once you are back online") && !isOffline("a repository is unreachable") && !isOffline(""));
ok("0369: a row while downloading: its bytes of its size; waiting or done, its size alone", rowRight("downloading", 90.4 * MB, 141 * MB) === "90.4 MB / 141 MB" && rowRight("waiting", 0, 9.6 * MB) === "9.6 MB" && rowRight("downloaded", 10.1 * MB, 10.1 * MB) === "10.1 MB");
ok("0369: a row while installing: Installed, Installing or Waiting", installRow("a", { a: true }, "b") === "Installed" && installRow("b", { a: true }, "b") === "Installing" && installRow("c", { a: true }, "b") === "Waiting");
ok("0369: a package the pass holds back is said so, never Waiting or Installing (CodeRabbit on #428)", installRow("linux", {}, "firefox", ["firefox"]) === "Held back" && installRow("firefox", {}, "firefox", ["firefox"]) === "Installing" && installRow("mesa", {}, "", []) === "Waiting");
ok("0369: a package the update removes waits, never held back (Greptile on #428)", installRow({ name: "old", dropped: true }, {}, "firefox", ["firefox"]) === "Waiting" && installRow({ name: "old", dropped: true }, { old: true }, "", ["firefox"]) === "Removed");
ok("0369: the package installing is the first of the pass own targets not done; none when the targets are unknown (CodeRabbit on #428)", activePackage([{ name: "linux" }, { name: "firefox" }, { name: "mesa" }], { mesa: true }, ["firefox", "mesa"]) === "firefox" && activePackage([{ name: "linux" }], {}, []) === "" && activePackage([{ name: "a" }], { a: true }, ["a"]) === "" && activePackage([{ name: "gone", dropped: true }, { name: "b" }], {}, ["gone", "b"]) === "b");
ok("0369: a live update elsewhere wins over an old Connection lost (CodeRabbit on #428)", windowState({ error: "Connection lost — nothing was changed.", elsewhere: true }) === "elsewhere");
ok("0369: done in one line", doneLine(14, 386 * MB) === "14 packages, 386 MB" && doneLine(1, 0) === "1 package");
ok("0369: an epoch-only change shows the whole versions (Greptile on #428)", versions({ from: "1:2.4-1", to: "2:2.4-1" }) === "1:2.4-1 → 2:2.4-1");
ok("0369: done counts only what was installed; held back packages are said, never Installed (Greptile on #428)", (() => { const rows = [{ name: "linux", size: 100 * MB }, { name: "linux-headers", size: 20 * MB }, { name: "firefox", size: 80 * MB }]; const all = doneSummary(rows, { linux: true, "linux-headers": true, firefox: true }); const held = doneSummary(rows, { firefox: true }); return all.big === "Up to date" && all.small === "3 packages, 200 MB" && held.big === "Updated" && held.small === "1 package, 80.0 MB · 2 not updated" && doneRow({ name: "linux" }, { firefox: true }) === "Not updated" && doneRow({ name: "firefox" }, { firefox: true }) === "Installed" && doneRow({ name: "old", dropped: true }, { old: true }) === "Removed"; })());
ok("0369: the window state from the service", windowState({ updating: true, step: "download" }) === "downloading" && windowState({ updating: true, step: "sync" }) === "downloading" && windowState({ updating: true, step: "install" }) === "installing" && windowState({ updating: true, step: "snapshot" }) === "installing" && windowState({ updating: true, step: "check" }) === "installing" && windowState({ finished: true }) === "done" && windowState({ error: "Connection lost — nothing was changed." }) === "offline" && windowState({ elsewhere: true }) === "elsewhere" && windowState({ updating: true, elsewhere: true, step: "download" }) === "downloading" && windowState({}) === "ready");
ok("0369: an update runs only while the process its record names lives, started then, never a zombie", ownerRunning("pid=31337\nstart=99\n", "31337 (simurvan) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 99 0") === 31337 && ownerRunning("pid=31337\nstart=99\n", "31337 (simur van) Z 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 99 0") === 0 && ownerRunning("pid=31337\nstart=99\n", "31337 (simurvan) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 42 0") === 0 && ownerRunning("pid=31337\nstart=99\n", "") === 0 && ownerRunning("", "x") === 0 && ownerRunning("rubbish", "x") === 0);
')
check "0369: the queue line carries each package's versions: new from pacman's print, old from the local database" bash -c 'grep -qF "args.extend([\"--print-format\", progress::INCOMING_FORMAT]);" "$1" && grep -qF "progress::with_installed(&mut list, &installed);" "$1" && grep -qF "\"from\": i.from, \"to\": i.version" "$2"' _ "$ROOT/crates/simurvan-system/src/update.rs" "$ROOT/crates/simurvan-system/src/progress.rs"
check "0369: the queue's versions reach the rows; the version is muted after the name, elided in the middle, never wrapped" bash -c 'grep -qF "{ size: x.size }, x.to ? { from: x.from || \"\", to: x.to } : {}" "$2" && grep -qF "text: Fmt.versions(row.modelData)" "$1" && grep -qF "elide: Text.ElideMiddle" "$1" && grep -qF "wrapMode: Text.NoWrap" "$1"' _ "$UW" "$UL"
check "0369: three numbers and one accent bar, the window s one light; rows bars neutral" bash -c 'grep -qF "Fmt.speedText(Updates.speed)" "$1" && grep -qF "Fmt.leftOf(Updates.stepTotal)" "$1" && grep -qF "Fmt.countOf(" "$1" && test "$(grep -c "color: Theme.accent$" "$1")" = 1 && grep -qF "color: Theme.subtext // the row" "$1"' _ "$UW"
check "0369: the header is the name alone; no icon, no key hints, no accent line on rows" bash -c 'grep -qF "text: \"System update\"" "$1" && ! grep -qF "name: \"refresh\"" "$1" && ! grep -qE "KeyHints|hints:" "$1" && ! grep -qF "IconButton" "$1"' _ "$UW"
check "0369: connection lost says nothing was changed and offers Update again" bash -c 'grep -qF "\"Connection lost\"" "$1" && grep -qF "\"Nothing was changed. Update again once you are back online.\"" "$1" && grep -qF "name: \"wifi-off\"" "$1" && grep -qF "text: \"Update again\"" "$1"' _ "$UW"
check "0369: done says Up to date and how much; a restart keeps Restart now and Later" bash -c 'grep -qF "\"Up to date\"" "$1" && grep -qF "Fmt.doneSummary(win.rows, Updates.installed)" "$1" && grep -qF "Fmt.doneRow(row.modelData, Updates.installed)" "$1" && grep -qF "text: \"Restart now\"" "$1" && grep -qF "text: \"Later\"" "$1"' _ "$UW"
check "0369: the service keeps the speed and the phase and lights the package moving most" bash -c 'grep -qF "root.speed = p.speed || 0;" "$1" && grep -qF "root.phase = p.phase || \"\";" "$1" && grep -qF "root.moving = Fmt.movingMost(root.got, p.files) || root.moving;" "$1"' _ "$US"
check "0369: a running update is read from its owner record by files, no program (ADR 0312); a reopened window never shows the last reading (CodeRabbit on #428)" bash -c 'grep -qF "root.elsewherePid = 0;
        root.readOwner();" "$1" && grep -qF "path: \"/run/simurvan/update-owner\"" "$1" && grep -qF "Fmt.ownerRunning(" "$1" && ! grep -qF "\"--status\"" "$1"' _ "$US"
check "0369: keyboard first: Escape closes or hides, Enter presses the default button" bash -c 'grep -qF "Keys.onEscapePressed: Updates.closeWindow()" "$1" && grep -qF "Keys.onReturnPressed: win.first().clicked(false)" "$1" && grep -qF "Keys.onEnterPressed: win.first().clicked(false)" "$1"' _ "$UW"
check "0369: the install pass names its own targets and the window lights only one of them (CodeRabbit on #428)" bash -c 'grep -qF "step(&Step::Targets(" "$1" && grep -qF "root.targets = p.packages || [];" "$2" && grep -qF "Fmt.activePackage(win.rows, Updates.installed, Updates.targets)" "$3" && grep -qF "Fmt.installRow(row.modelData, Updates.installed, win.current, Updates.targets)" "$3"' _ "$ROOT/crates/simurvan-system/src/progress.rs" "$US" "$UW"
check "ADR 0369: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0369-the-update-window-larger-and-clearer.md" ]] && grep -qF "0369-the-update-window-larger-and-clearer.md" "$1/docs/adr/README.md"' _ "$ROOT"

# ---- ADR 0370: the bar glyph's Scroll dots and Stack count
LL=$ROOT/shell/services/LayoutsLogic.js
tally < <(js "$LL" '
const W = (a, x, ws, fl) => ({ address: a, at: [x, 40], workspace: ws, floating: !!fl });
const wins = [W("0xa", 0, 3), W("0xb", 900, 3), W("0xc", 1800, 3), W("0xd", 900, 3), W("0xe", 50, 3, true), W("0xf", 0, 4)];
ok("0370: Scroll counts the columns of the workspace tiled windows, the focused one lit", JSON.stringify(tape(wins, 3, "0xb")) === JSON.stringify({ index: 1, count: 3 }));
ok("0370: a window sharing a column counts once; a floating one and another workspace never", tape(wins, 3, "0xd").count === 3 && tape(wins, 3, "0xd").index === 1);
ok("0370: no focus on the workspace: no lit dot", tape(wins, 3, "0xf").index === -1 && tape(wins, 3, "").index === -1);
ok("0370: the dots: none for one column, one each up to five, lit where the focus is", dots(tape(wins, 4, "0xf")).length === 0 && JSON.stringify(dots({ index: 2, count: 3 })) === "[false,false,true]");
ok("0370: more than five columns keep five dots, the ends lit at the ends", dots({ index: 0, count: 9 }).length === 5 && dots({ index: 0, count: 9 })[0] && dots({ index: 8, count: 9 })[4] && dots({ index: 4, count: 9 })[2]);
ok("0370: Stack says which window of how many, as 2 / 4", stackText(wins, 3, "0xb") === "2 / 4" && stackText(wins, 3, "0xa") === "1 / 4");
ok("0370: Stack with one window or no focus there says nothing", stackText(wins, 4, "0xf") === "" && stackText(wins, 3, "0xf") === "");
ok("0370: a window Hyprland has not described yet is left out, never a crash", tape([{ address: "0x1" }, W("0x2", 0, 3)], 3, "0x2").count === 1 && stackText([null, W("0x2", 0, 3)], 3, "0x2") === "");
')
check "0370: the bar glyph shows the Scroll dots and the Stack count from the logic, muted, no numeric radius" bash -c 'grep -qF "LayoutsLogic.dots(" "$1" && grep -qF "LayoutsLogic.stackText(" "$1" && grep -qF "id: tapeDotsRow" "$1" && grep -qF "id: stackCountText" "$1"' _ "$ROOT/shell/bar/Bar.qml"
check "0370: no id in the glyph shares a property name, so width and the spoken name read the values (an id wins over a property in QML)" bash -c '! grep -qE "id: (tapeDots|stackCount)$" "$1"' _ "$ROOT/shell/bar/Bar.qml"
check "0370: the service reads the windows again only on window events and only for Scroll or Stack (no polling)" bash -c 'grep -qF "Hyprland.refreshToplevels()" "$1" && grep -qF "root.wantsWindows" "$1" && ! grep -qF "Timer {" "$1"' _ "$ROOT/shell/services/Layouts.qml"

# ---- ADR 0374: the update channel's box
CL=$ROOT/shell/services/ChannelLogic.js
tally < <(js "$CL" '
const P = (then, v, have) => ({ published: true, version: v, have: have, then: then });
ok("0374 review: a failed read ends, said, no button", box("stable", false, { failed: true }, false).head === "Could not read Stable" && box("stable", false, { failed: true }, false).go === "");
ok("0374: reading says so, no button", box("rc", false, {}, true).go === "" && box("rc", false, {}, true).head === "Reading Release candidate");
ok("0374: no candidate published: said, no button", box("rc", false, { published: false }, false).head === "No release candidate now" && box("rc", false, { published: false }, false).go === "");
ok("0374: newer: the version first, a snapshot kept, Switch and update", box("rc", false, P("newer", "0.2.0-rc.1", "0.1.0"), false).head === "Simurvan 0.2.0-rc.1" && box("rc", false, P("newer", "0.2.0-rc.1", "0.1.0"), false).go === "Switch and update" && box("rc", false, P("newer", "0.2.0-rc.1", "0.1.0"), false).lines.indexOf("A snapshot of this system is kept first") >= 0);
ok("0374: behind this machine: nothing taken back, Switch only", box("stable", false, P("older", "0.1.0", "0.2.0-rc.2"), false).lines[0] === "Nothing is taken back" && box("stable", false, P("older", "0.1.0", "0.2.0-rc.2"), false).go === "Switch" && box("stable", false, P("older", "0.1.0", "0.2.0-rc.2"), false).head.indexOf("you have 0.2.0-rc.2") > 0);
ok("0374: the channel followed: its version, no button", box("edge", true, P("same", "0.2.0", "0.2.0"), false).go === "" && box("edge", true, P("same", "0.2.0", "0.2.0"), false).head === "Simurvan 0.2.0");
')
check "0374: the rows are icon and name only, the box under the row, and the page runs nothing itself" bash -c 'grep -qF "icon: rowBox.modelData.icon" "$1" && ! grep -qE "^ +detail:" "$1" && grep -qF "Logic.box(" "$1" && ! grep -qF "Process {" "$1"' _ "$ROOT/shell/launcher/channel/ChannelView.qml"
check "0374: Switch and update is one password: simurvan update --channel" bash -c 'grep -qF "[\"--channel\", channel]" "$1" && grep -qF "Updates.update(id)" "$2"' _ "$ROOT/shell/services/Updates.qml" "$ROOT/shell/launcher/channel/ChannelView.qml"
check "0374: Channel sits in the Updates list and its icons are drawn here" bash -c 'grep -qF "\"menu:channel\"" "$1" && grep -qF "\"menu:channel\"" "$2" && grep -qF "\"shield-check\":" "$3" && grep -qF "\"flask\":" "$3"' _ "$ROOT/shell/launcher/system/SystemLists.js" "$ROOT/system/usr/share/simurvan/actions.json" "$ROOT/shell/components/Icons.js"
check "0374: the channel is read when Updates or Channel opens, never at the shell start" bash -c '! grep -qF "Component.onCompleted" "$1" && grep -qF "Channel.refresh()" "$2"' _ "$ROOT/shell/services/Channel.qml" "$ROOT/shell/launcher/system/SysListView.qml"
check "0374 review: an old peek never stands for a newer box: the last ask is read next and an answer must name its channel" bash -c 'grep -qF "root.nextPeek = id;" "$1" && grep -qF "if (peeker.reading !== root.peekId)" "$1" && grep -qF "j.channel !== peeker.reading" "$1"' _ "$ROOT/shell/services/Channel.qml"
check "0374 review: a failed switch keeps its error and box: error set before setting, the box closes on followed only" bash -c 'awk "/id: setter/,0" "$1" | grep -n "root.error\\|root.setting = false" | tail -n 1 | grep -qF "root.setting = false" && grep -qF "signal followed(string id)" "$1" && grep -qF "function onFollowed(id)" "$2" && ! grep -qF "onSettingChanged" "$2"' _ "$ROOT/shell/services/Channel.qml" "$ROOT/shell/launcher/channel/ChannelView.qml"
check "0374 review: a refresh asked during a read runs after it" bash -c 'grep -qF "root.refreshAgain = true;" "$1" && grep -qF "if (root.refreshAgain) {" "$1"' _ "$ROOT/shell/services/Channel.qml"
check "0374 review: Switch and update asked during a check waits for it, and starts before the panel opens" bash -c 'grep -qF "root.queued = true;" "$1" && grep -qF "if (root.queued) {" "$1" && grep -A1 -F "Updates.update(id);" "$2" | grep -qF "Ui.launcherOpen = false;"' _ "$ROOT/shell/services/Updates.qml" "$ROOT/shell/launcher/channel/ChannelView.qml"
check "0374 review: Channel opens inside the card from the Updates list, so back is the list, and the row names the channel" bash -c 'grep -qF "function openRow(it)" "$1" && ! grep -qF "Menu.open(row.modelData)" "$1" && grep -qF "MenuText.channelName(Channel.channel)" "$1"' _ "$ROOT/shell/launcher/system/SysListView.qml"
check "ADR 0374: the record is written and indexed" bash -c '[[ -f "$1/docs/adr/0374-update-channels-stable-rc-edge.md" ]] && grep -qF "0374-update-channels-stable-rc-edge.md" "$1/docs/adr/README.md"' _ "$ROOT"

echo "shell logic: $PASS passed, $FAIL failed"
((FAIL == 0))
