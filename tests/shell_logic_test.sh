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
ok("0072: the field is under the bird, on the screen, the longest line on it",
   sizes.every(([w, h]) => { const l = layout(w, h);
       return l.featherY > l.y + l.height && l.lineY > l.featherY && l.lineY + l.gap + 20 < h &&
              w / 2 - l.lineMax / 2 >= 0 && w / 2 + l.lineMax / 2 <= w; }));
ok("0072 (2026-12-10): no place for a lock or an eye",
   sizes.every(([w, h]) => { const l = layout(w, h); return !("lockX" in l) && !("eyeX" in l) && !("iconY" in l); }));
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
')
C2=$ROOT/shell/greeter/HandoffCover.qml
check "0074: the cover fills from Handoff.js and leaves when complete" bash -c 'grep -qF "progress = H.shown(progress, seen)" "$1" && grep -qF "H.complete(seen)" "$1"' _ "$C2"
check "0074: the cover only in a session greetd started, once" bash -c 'grep -qF "Quickshell.env(\"SIMURVAN_HANDOFF\") === \"1\"" "$1" && grep -qF "/simurvan-handoff-done" "$1"' _ "$C2"
check "0074: one cover layer, at the top, taking no input" bash -c 'grep -qF "WlrLayershell.namespace: \"simurvan-cover\"" "$1" && grep -qF "WlrLayer.Overlay" "$1" && grep -qF "mask: Region {}" "$1" && grep -qF "WlrKeyboardFocus.None" "$1"' _ "$C2"
check "0074: one monotonic fade, from 1 to 0" bash -c 'grep -A4 "id: fadeOut" "$1" | grep -qF "from: 1" && grep -A5 "id: fadeOut" "$1" | grep -qF "to: 0"' _ "$C2"
check "0074: it logs the speed line when the desktop is on the screen" bash -c 'grep -qF "\"SIMURVAN-HANDOFF enter-to-desktop=\"" "$1" && grep -qF "\"systemd-cat\", \"-t\", \"simurvan-handoff\"" "$1" && grep -qF "onFinished: root.revealed()" "$1"' _ "$C2"
# The login bench (tests/e2e/bench-guest.sh) reads Return to the desktop's
# first frame from the same line: first=, when the cover's first frame was
# swapped on every screen (Ui.coverDrawn), never a step of the line.
check "the speed line says when the desktop's first frame was on every screen (first=)" bash -c 'grep -qF "\" first=\" + first" "$1" && grep -qF "const drawn = Ui.handoffAt.drawn;" "$1" && grep -A2 "Object.keys(n).length >= Quickshell.screens.length) {" "$2" | grep -qF "root.handoffAt = Object.assign({}, root.handoffAt, { drawn: Date.now() });"' _ "$C2" "$ROOT/shell/services/Ui.qml"
check "0074: logout fades the cover in, then Hyprland exits" bash -c 'grep -A9 "id: fadeIn" "$1" | grep -qF "onFinished: leave.running = true" && grep -qF "command: [\"hyprctl\", \"dispatch\", \"hl.dsp.exit()\"]" "$1"' _ "$C2"
check "0074: the power page logs out through the cover" grep -qF 'Ui.logout();' "$ROOT/shell/panels/pages/PowerPage.qml"
check "0074: the shell starts the wallpaper and the cover" bash -c 'grep -qF "Wallpaper {}" "$1" && grep -qF "HandoffCover {}" "$1"' _ "$ROOT/shell/shell.qml"
check "0074: the wallpaper, the island and the rail each say they are up" bash -c 'grep -qF "Ui.handoffScreen(\"wallpaper\")" "$1" && grep -qF "Ui.handoffScreen(\"island\")" "$2" && grep -qF "Ui.handoffScreen(\"rail\")" "$3"' _ "$ROOT/shell/bar/Wallpaper.qml" "$ROOT/shell/bar/Island.qml" "$ROOT/shell/bar/Rail.qml"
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

echo "shell logic: $PASS passed, $FAIL failed"
((FAIL == 0))
