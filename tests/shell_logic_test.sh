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
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx);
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
ok("SH-L5: every name is the last argument, straight after --",
   names.every(n => [connect(n, false), connect(n, true), forget(n)].every(a =>
       a.length >= 2 && a[a.length - 1] === n && a[a.length - 2] === "--" && a.indexOf("--") === a.length - 2)));
')
check "SH-L5: Status.qml imports the argument lists" grep -qF 'import "WifiArgs.js" as WifiArgs' "$STATUS"
check "SH-L5: Status.qml connects and forgets only through them" bash -c 'grep -qF "WifiArgs.connect(ssid, password !== undefined)" "$1" && grep -qF "WifiArgs.forget(ssid)" "$1"' _ "$STATUS"
check "SH-L5: no Wi-Fi argument list of Status.qml puts a name before --" bash -c '! grep -qE "\[\"wifi\", \"(connect|forget)\"" "$1"' _ "$STATUS"

# ---- ADR 0072: the login screen's layout, the boot screen's (Zafaran.js)
Z=$ROOT/shell/greeter/Zafaran.js
tally < <(js "$Z" '
const sizes = [[1024, 768], [1280, 800], [1920, 1080], [3840, 2160], [2560, 1080], [800, 1280]];
ok("0072: the bird is a third of the height, never wider than half the width, on every screen",
   sizes.every(([w, h]) => { const l = layout(w, h); return l.height <= h * 0.34 + 1 && l.width <= w * 0.5 + 1 && l.height >= Math.min(h * 0.34, w * 0.5 * birdH / birdW) - 2; }));
ok("0072: the bird is centred, a little above the middle",
   sizes.every(([w, h]) => { const l = layout(w, h); return Math.abs(l.x + l.width / 2 - w / 2) <= 1 && l.y + l.height / 2 < h / 2; }));
ok("0072: the field is under the bird, on the screen, the lock left of the line, the eye right of it",
   sizes.every(([w, h]) => { const l = layout(w, h);
       return l.featherY > l.y + l.height && l.lineY > l.featherY && l.lineY + l.gap + 20 < h &&
              l.lockX >= 0 && l.lockX + l.icon < w / 2 - l.lineMax / 2 && l.eyeX > w / 2 + l.lineMax / 2 && l.eyeX + l.icon <= w; }));
ok("0072: one picture at any scale: twice the screen is twice the field",
   (() => { const a = layout(1920, 1080), b = layout(3840, 2160); return Math.abs(b.lineY - 2 * a.lineY) <= 2 && Math.abs(b.icon - 2 * a.icon) <= 1; })());
const l = layout(1280, 800);
ok("0072: the hairline grows from its rest with each character",
   lineWidth(l, 0) === Math.floor(l.lineRest) && lineWidth(l, 1) > lineWidth(l, 0) && lineWidth(l, 8) > lineWidth(l, 7));
ok("0072: ... never past its longest", lineWidth(l, 64) <= l.lineMax && lineWidth(l, 1000) === lineWidth(l, 64));
ok("0072: a feather for each character, up to the most there is room for",
   featherCount(0) === 0 && featherCount(5) === 5 && featherCount(100) === feathers && feathers * l.featherStep <= l.lineMax);
ok("0072: a wrong password says nothing (the ember line says it)", failureWords("Wrong password") === "");
ok("0072: what PAM said is shown", failureWords("The account is locked due to 3 failed logins.") === "The account is locked due to 3 failed logins.");
ok("0072: the text login a second prompt needs is shown", failureWords("This account needs the text login (Ctrl+Alt+F2)").indexOf("Ctrl+Alt+F2") >= 0);
')
check "0072: Greeter.qml lays the screen out with Zafaran.js" bash -c 'grep -qF "import \"Zafaran.js\" as Z" "$1" && grep -qF "Z.layout(width, height)" "$1" && grep -qF "Z.failureWords(root.message)" "$1"' _ "$GREETER"

echo "shell logic: $PASS passed, $FAIL failed"
((FAIL == 0))
