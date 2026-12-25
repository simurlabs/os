#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node scripts
# ADR 0325: the Fingerprint room. Its logic (shell/services/Fingerprint.js)
# run with node; its print (shell/components/FingerprintPrint.js) held to
# the script that writes it; the room, the service and the menu's entry
# read from the source.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
command -v node >/dev/null || { echo "missing: node"; exit 1; }

js() {
    JS_CHECKS=$2 node - "$1" <<'EOF'
const fs = require("fs"), vm = require("vm");
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read " + process.argv[2]); process.exit(0); }
const ctx = { console };
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx); }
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
            *) FAIL=$((FAIL + 1)) && printf '%s\n' "$line" ;;
        esac
    done
}

F=$ROOT/shell/services/Fingerprint.js
tally < <(js "$F" '
ok("0325: a stage read", event("Enroll result: enroll-stage-passed").kind === "passed");
ok("0325: the print saved", event("Enroll result: enroll-completed").kind === "done");
ok("0325: a touch not used says why", event("Enroll result: enroll-finger-not-centered").kind === "retry" && event("Enroll result: enroll-finger-not-centered").why === "finger-not-centered" && event("Enroll result: enroll-retry-scan").why === "retry-scan" && event("Enroll result: enroll-swipe-too-short").kind === "retry" && event("Enroll result: enroll-remove-and-retry").kind === "retry");
ok("0325: anything else ends it, saying why", event("Enroll result: enroll-duplicate").kind === "failed" && event("Enroll result: enroll-duplicate").why === "duplicate" && event("Enroll result: enroll-disconnected").kind === "failed");
ok("0325: other lines are nothing", event("Using device /net/reactivated/Fprint/Device/0") === null && event("Enrolling right-index-finger finger.") === null && event("") === null && event(null) === null);

// Twelve stages over five parts: the middle first, the left last.
ok("0325: no part read before the first touch", read(0, 12) === 0 && next(0, 12) === 0);
ok("0325: the stages shared out over the parts", read(3, 12) === 1 && read(5, 12) === 2 && read(6, 12) === 2 && read(10, 12) === 4 && read(11, 12) === 4);
ok("0325: the whole print only with the last stage", read(12, 12) === 5 && next(12, 12) === -1 && read(13, 12) === 5);
ok("0325: a reader of five stages: one part a touch", [1, 2, 3, 4, 5].map(d => read(d, 5)).join() === "1,2,3,4,5");
ok("0325: a reader of 20 stages still ends on the left", next(19, 20) === 4 && read(20, 20) === 5);
ok("0325: a reader that says no stages is taken as one", read(0, 0) === 0 && read(1, 0) === 5);
ok("0325: the parts parts, in the print order", zones.join() === "middle,tip,right,lower,left");

ok("0325: first, the middle of the finger", words("reading", 0, 12, "", "right-index-finger")[0] === "Lay your finger on the reader" && words("reading", 0, 12, "", "right-index-finger")[1] === "Right index finger, the middle of it, flat");
ok("0325: then each side by name", words("reading", 3, 12, "", "right-index-finger")[0] === "Now its tip" && words("reading", 10, 12, "", "right-index-finger")[0] === "Now its left side" && words("reading", 10, 12, "", "right-index-finger")[1] === "Roll your finger a little and press its left side on the reader");
ok("0325: a touch not used: try again, and what to change for that part", words("retry", 10, 12, "finger-not-centered", "right-index-finger")[0] === "Not read, try again" && words("retry", 10, 12, "finger-not-centered", "")[1] === "Lay its left side in the middle of the reader" && words("retry", 0, 12, "retry-scan", "")[1] === "Press the middle of your finger flat, and hold it still");
ok("0325: the whole print read", words("read", 12, 12, "", "left-thumb")[0] === "Your whole print is read" && words("read", 12, 12, "", "left-thumb")[1] === "Left thumb");
ok("0325: a finger already set, said plainly", words("failed", 2, 12, "duplicate", "")[1] === "This finger is already set");

ok("0325: fingers by the names a person uses", fingerName("right-index-finger") === "Right index finger" && fingerName("left-thumb") === "Left thumb" && fingerName("left-little-finger") === "Left little finger" && fingerName("nose") === "");
ok("0325: the fingers set, from fprintd-list", enrolled("Fingerprints for user saman on Goodix (press):\n - #0: right-index-finger\n - #1: left-thumb\n").join() === "right-index-finger,left-thumb" && enrolled("User saman has no fingers enrolled for Goodix.").length === 0);
ok("0325: the next finger: the right index first, then the first not set", nextFinger([]) === "right-index-finger" && nextFinger(["right-index-finger"]) === "left-index-finger" && nextFinger(fingers) === "");
ok("0325: the reader from busctl", devicePath("o \"/net/reactivated/Fprint/Device/0\"\n") === "/net/reactivated/Fprint/Device/0" && devicePath("") === "" && stagesOf("i 12\n") === 12 && stagesOf("i 0") === 0 && stagesOf("x") === 0);
')

# The print: written by its script, the same on every run; five parts.
P=$ROOT/shell/components/FingerprintPrint.js
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
check "0325: the print is what packaging/art/make-fingerprint.py writes" \
    bash -c 'python3 "$1/packaging/art/make-fingerprint.py" "$2/p.js" && cmp -s "$2/p.js" "$3"' _ "$ROOT" "$tmp" "$P"
tally < <(js "$P" '
ok("0325: the print has ridges in all five parts", [0, 1, 2, 3, 4].every(z => pieces.filter(p => p.z === z).length >= 3));
ok("0325: every piece is a path inside the print box", pieces.every(p => /^M[0-9. L-]+$/.test(p.d) && p.d.split(/[ ML]+/).filter(Boolean).map(Number).every(v => v >= -1 && v <= 301)));
ok("0325: the print box", width === 260 && height === 300);
')

S=$ROOT/shell/services/Fingerprint.qml
R=$ROOT/shell/launcher/FingerprintRoom.qml
check "0325: the reader is asked of fprintd, and the menu shows the entry only with one" \
    bash -c 'grep -qF "GetDefaultDevice" "$1" && grep -qF "if (when === \"fingerprint\")" "$2" && grep -qF "return Fingerprint.hasReader;" "$2"' _ "$S" "$ROOT/shell/services/System.qml"
check "0325: the menu's System group has Fingerprint" \
    python3 -c 'import json,sys; a=[x for x in json.load(open(sys.argv[1]))["actions"] if x["id"]=="shell:fingerprint"]; sys.exit(not (a and a[0]["group"]=="system" and a[0]["when"]=="fingerprint" and a[0]["icon"]=="fingerprint"))' "$ROOT/system/usr/share/simurvan/actions.json"
check "0325: the menu opens the room" grep -qF 'else if (kind === "shell" && name === "fingerprint") Fingerprint.open();' "$ROOT/shell/services/Menu.qml"
check "0325: enrolment through fprintd-enroll, its lines read one by one" \
    bash -c 'grep -qF "[\"fprintd-enroll\", \"-f\", root.finger]" "$1" && grep -qF "SplitParser" "$1" && grep -qF "Logic.event(" "$1"' _ "$S"
check "0325: Read again takes the new print away first; leaving before Set does too" \
    bash -c 'grep -qF "[\"fprintd-delete\", root.user, \"-f\", root.finger]" "$1" && grep -qF "function again()" "$1" && grep -qF "function cancel()" "$1"' _ "$S"
check "0325: the room is the whole screen over the veiled desktop, like the Themes room" \
    bash -c 'grep -qF "WlrLayershell.namespace: \"simurvan-fingerprint\"" "$1" && grep -qF "WlrLayer.Overlay" "$1" && grep -qF "Theme.dark ? 0.78 : 0.72" "$1"' _ "$R"
check "0325: the room takes the keyboard only while open; Esc leaves, Enter sets, R reads again" \
    bash -c 'grep -qF "WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" "$1" && grep -qF "Keys.onEscapePressed: Fingerprint.cancel()" "$1" && grep -qF "Fingerprint.set()" "$1" && grep -qF "Qt.Key_R" "$1"' _ "$R"
check "0325: Set and Read again, side by side, once the print is read" \
    bash -c 'grep -qF "text: \"Read again\"" "$1" && grep -qF "text: \"Set\"" "$1" && grep -qF "visible: Fingerprint.state === \"read\"" "$1"' _ "$R"
check "0325: the print lights part by part in the accent, the next part glowing softly" \
    bash -c 'grep -qF "import \"FingerprintPrint.js\" as Print" "$1" && grep -qF "OpacityAnimator" "$1" && grep -qF "ColorAnimation" "$1" && grep -qF "Theme.accent" "$1"' _ "$ROOT/shell/components/FingerprintPrint.qml"
check "0325: the room is made on every screen" grep -qF 'FingerprintRoom {}' "$ROOT/shell/shell.qml"
check "0325: the fingerprint glyph is drawn" grep -q '"fingerprint": "M' "$ROOT/shell/components/Icons.js"
check "0325: fprintd comes on the medium (ADR 0324)" \
    bash -c 'grep -qF "\"fprintd\"," "$1" && grep -qP "^fprintd-enroll\tfprintd\tfprintd$" "$2"' _ "$ROOT/crates/simurvan-system/src/baseline.rs" "$ROOT/packaging/programs.tsv"

printf 'shell fingerprint: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
