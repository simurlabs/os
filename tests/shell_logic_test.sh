#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# The shell's own logic, kept in plain JavaScript libraries the QML imports
# (.pragma library), run here with node against stand-ins for what the QML
# hands them: the login screen's PAM conversation (shell/greeter/
# Conversation.js, audit SH-M1) and the `simurvan wifi` argument lists the
# panel runs (shell/services/WifiArgs.js, audit SH-L5). The QML that calls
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

echo "shell logic: $PASS passed, $FAIL failed"
((FAIL == 0))
