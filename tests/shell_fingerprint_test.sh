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
# has FILE TEXT: FILE holds TEXT, whitespace and line breaks taken as one
# space in both (qmlformat lays an object over several lines).
has() { tr -s ' \t\n' ' ' <"$1" | sed 's/{ /{/g; s/ }/}/g' | grep -qF -- "$(printf '%s' "$2" | tr -s ' \t\n' ' ' | sed 's/{ /{/g; s/ }/}/g')"; }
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

// The steps of the room (step()): every action the room takes comes from one.
const run = (evs, stages) => { let s = closed, acts = []; for (const e of evs) { const r = step(s, e, stages || 10); s = r.next; acts.push(r.actions.join(",")); } return { s: s, acts: acts }; };
const last = (evs) => run(evs).acts.pop();
const L = l => ({ kind: "line", line: "Enroll result: " + l });
const listed = (f) => ({ kind: "listed", ok: true, fingers: f || [] });
const unlisted = { kind: "listed", ok: false, fingers: [] };
const opened = [{ kind: "open" }, listed([])];
const toRead = opened.concat([{ kind: "line", line: "Enrolling right-index-finger finger." }], Array(9).fill(L("enroll-stage-passed")), [L("enroll-completed")]);
const R = (more) => toRead.concat(more);

// Opening: the finger comes from a list read now (CodeRabbit on #382:
// fprintd deletes the print of a finger when enrolling it, so a set finger must
// never be chosen from a list that is old, empty for want of an answer, or
// failed).
let r = run([{ kind: "open" }]);
ok("0325 (#382): opening shows the room and reads the list first, the reader not yet started", r.s.state === "checking" && r.acts[0] === "show,list" && r.s.finger === "");
r = run([{ kind: "open" }, listed(["right-index-finger", "left-index-finger"])]);
ok("0325 (#382): ... then reads the first finger not set", r.s.state === "starting" && r.s.finger === "right-thumb" && r.acts.pop() === "enrol");
r = run([{ kind: "open" }, unlisted]);
ok("0325 (#382): a list that failed starts nothing and says so", r.s.state === "unlisted" && r.acts.pop() === "" && words("unlisted", 0, 10, "", "")[0] === "The prints set could not be read");
ok("0325 (#382): ... Read again asks once more; Esc leaves", last([{ kind: "open" }, unlisted, { kind: "again" }]) === "list" && last([{ kind: "open" }, unlisted, { kind: "leave" }]) === "close");
ok("0325 (#382): every finger set: nothing starts", run([{ kind: "open" }, listed(fingers)]).s.state === "full" && last([{ kind: "open" }, listed(fingers)]) === "");
ok("0325 (#382): a list that was not asked for changes nothing", run([listed([])]).s.state === "" && run(R([listed([])])).s.state === "read");
ok("0325: Esc while the list is read: the room closes, nothing started", last([{ kind: "open" }, { kind: "leave" }]) === "close" && run([{ kind: "open" }, { kind: "leave" }, listed([])]).s.state === "");

r = run(toRead);
ok("0325: the stages lead to the print read, whole", r.s.state === "read" && r.s.done === 10 && read(r.s.done, 10) === 5);
ok("0325: stages never complete the print before fprintd does", run(opened.concat(Array(14).fill(L("enroll-stage-passed")))).s.done === 9);
ok("0325: a touch not used: retry, then reading again", run(opened.concat([L("enroll-finger-not-centered")])).s.why === "finger-not-centered" && run(opened.concat([L("enroll-retry-scan"), L("enroll-stage-passed")])).s.state === "reading");

// The reading ending without "completed" (CodeRabbit on #382: fprintd may
// have saved the print before its line came): the list says which.
r = run(opened.concat([L("enroll-stage-passed"), { kind: "enrolEnded" }]));
ok("0325 (#382): a reading that ends is checked against the list", r.s.state === "checking" && r.s.then === "ended" && r.acts.pop() === "list");
ok("0325 (#382): ... no print there: failed, Read again reads the same finger", run(opened.concat([{ kind: "enrolEnded" }, listed([])])).s.state === "failed" && last(opened.concat([{ kind: "enrolEnded" }, listed([]), { kind: "again" }])) === "enrol");
ok("0325 (#382): ... the print there: it is read, Set or Read again", run(opened.concat([{ kind: "enrolEnded" }, listed(["right-index-finger"])])).s.state === "read");
ok("0325 (#382): ... the list unanswered: whatever may be there is taken away, then it says it stopped", last(opened.concat([{ kind: "enrolEnded" }, unlisted])) === "remove" && run(opened.concat([{ kind: "enrolEnded" }, unlisted, { kind: "removed", ok: true }])).s.state === "failed");
ok("0325: the failure fprintd gives keeps its reason through the check", run(opened.concat([L("enroll-data-full"), { kind: "enrolEnded" }, listed([])])).s.why === "data-full");

// Leaving a reading: stopped, then checked, so nothing stays (CodeRabbit
// on #382).
r = run(opened.concat([{ kind: "leave" }]));
ok("0325 (#382): Esc while reading stops the reader, the room open until it has stopped", r.s.state === "stopping" && r.s.then === "leave" && r.acts.pop() === "stop");
ok("0325 (#382): ... stopped: the list is read", last(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }])) === "list");
ok("0325 (#382): ... nothing saved: the room closes", last(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }, listed([])])) === "close" && run(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }, listed([])])).s.state === "");
ok("0325 (#382): ... a print saved meanwhile: it is taken away before the room closes", last(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }, listed(["right-index-finger"])])) === "remove" && last(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }, listed(["right-index-finger"]), { kind: "removed", ok: true }])) === "close,list");
ok("0325 (#382): another surface while reading: stopped and checked the same way, never closing twice", last(opened.concat([{ kind: "hidden" }])) === "stop" && last(opened.concat([{ kind: "hidden" }, { kind: "enrolEnded" }, listed([])])) === "");
ok("0325: lines after the reader was asked to stop change nothing", run(opened.concat([{ kind: "leave" }, L("enroll-completed")])).s.state === "stopping");

ok("0325: Set keeps the print and closes", run(R([{ kind: "set" }])).s.state === "" && last(R([{ kind: "set" }])) === "close,list");
// Graphite and Greptile on #382: Read again, then Set before the print is
// gone, must neither close the room nor start a reading out of view.
r = run(R([{ kind: "again" }, { kind: "set" }]));
ok("0325 (#382): Read again takes the print away first; Set is refused meanwhile", r.s.state === "removing" && r.s.then === "again" && r.acts[r.acts.length - 2] === "remove" && r.acts[r.acts.length - 1] === "");
ok("0325 (#382): ... and the same finger is read again once it is gone", run(R([{ kind: "again" }, { kind: "set" }, { kind: "removed", ok: true }])).s.state === "starting" && run(R([{ kind: "again" }, { kind: "removed", ok: true }])).s.finger === "right-index-finger" && last(R([{ kind: "again" }, { kind: "removed", ok: true }])) === "list,enrol");
ok("0325 (#382): Read again twice runs one removal", last(R([{ kind: "again" }, { kind: "again" }])) === "");
ok("0325 (#382): the room closed by another surface while removing: no reading starts", run(R([{ kind: "again" }, { kind: "hidden" }, { kind: "removed", ok: true }])).s.state === "" && last(R([{ kind: "again" }, { kind: "hidden" }, { kind: "removed", ok: true }])) === "list");
// Greptile on #382: leaving before Set keeps nothing, and a removal that
// fails is never silent.
r = run(R([{ kind: "leave" }]));
ok("0325 (#382): leaving a read print takes it away, the room open until it is gone", r.s.state === "removing" && r.s.then === "leave" && r.acts.pop() === "remove");
ok("0325 (#382): ... gone: the room closes", last(R([{ kind: "leave" }, { kind: "removed", ok: true }])) === "close,list");
r = run(R([{ kind: "leave" }, { kind: "removed", ok: false }]));
ok("0325 (#382): ... refused: the room stays and says the print is still kept", r.s.state === "kept" && r.acts.pop() === "list" && words("kept", 10, 10, "", "")[0] === "The print is still kept");
ok("0325 (#382): from kept: Set keeps it, Read again takes it away again, leaving tries again", run(R([{ kind: "leave" }, { kind: "removed", ok: false }, { kind: "set" }])).s.state === "" && run(R([{ kind: "leave" }, { kind: "removed", ok: false }, { kind: "again" }])).s.state === "removing" && run(R([{ kind: "leave" }, { kind: "removed", ok: false }, { kind: "leave" }])).s.then === "leave");
ok("0325 (#382): closed by another surface and refused: said in a notification", last(R([{ kind: "hidden" }, { kind: "removed", ok: false }])) === "warn,list" && run(R([{ kind: "hidden" }, { kind: "removed", ok: false }])).s.state === "");
ok("0325: the end of a stopped reading, after the room closed, changes nothing", run(opened.concat([{ kind: "leave" }, { kind: "enrolEnded" }, listed([]), { kind: "enrolEnded" }, L("enroll-completed")])).s.state === "");
ok("0325: the room opens only when closed (not while a print is taken away)", run(R([{ kind: "hidden" }, { kind: "open" }])).s.state === "removing");
ok("0325: the own close of the room is nothing to it", last(R([{ kind: "set" }, { kind: "hidden" }])) === "");
ok("0325: a removal result with nothing being removed changes nothing", run([{ kind: "removed", ok: false }]).s.state === "");
ok("0325: Esc while the print is being taken away waits", run(R([{ kind: "again" }, { kind: "leave" }])).s.then === "again");
ok("0325: only running states have a part to lay next", running("starting") && running("reading") && running("retry") && !running("read") && !running("removing") && !running("kept") && !running("checking") && !running("stopping"));
// Every state, every event: step() always answers with a state it knows
// and only the actions it names, and "close" only with the room closed.
const STATES = ["", "checking", "unlisted", "full", "starting", "reading", "retry", "stopping", "read", "removing", "kept", "failed"];
const THENS = ["", "open", "ended", "leave", "hidden", "again"];
const EVENTS = [{ kind: "open" }, listed([]), listed(["right-index-finger"]), unlisted, L("enroll-stage-passed"), L("enroll-completed"), L("enroll-failed"), { kind: "enrolEnded" }, { kind: "set" }, { kind: "again" }, { kind: "leave" }, { kind: "hidden" }, { kind: "removed", ok: true }, { kind: "removed", ok: false }];
const ACTIONS = ["show", "close", "list", "enrol", "stop", "remove", "warn"];
let total = true;
for (const st of STATES) for (const th of THENS) for (const e of EVENTS) {
    const r = step({ state: st, then: th, done: 3, why: "", finger: "right-index-finger" }, e, 10);
    if (STATES.indexOf(r.next.state) < 0 || r.actions.some(a => ACTIONS.indexOf(a) < 0) || (r.actions.indexOf("close") >= 0 && r.next.state !== "") || (r.actions.indexOf("enrol") >= 0 && (r.next.state !== "starting" || r.next.finger === "")) || (r.actions.indexOf("remove") >= 0 && r.next.state !== "removing"))
        total = false;
}
ok("0325: every state and event: a known state, known actions, close only closed, enrol only starting a finger, remove only removing", total);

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
R=$ROOT/shell/launcher/system/FingerprintRoom.qml
check "0325: the reader is asked of fprintd, and the menu shows the entry only with one" \
    bash -c 'grep -qF "GetDefaultDevice" "$1" && grep -qF "if (when === \"fingerprint\")" "$2" && grep -qF "return Fingerprint.hasReader;" "$2"' _ "$S" "$ROOT/shell/services/System.qml"
check "0325: the menu's System group has Fingerprint" \
    python3 -c 'import json,sys; a=[x for x in json.load(open(sys.argv[1]))["actions"] if x["id"]=="shell:fingerprint"]; sys.exit(not (a and a[0]["group"]=="system" and a[0]["when"]=="fingerprint" and a[0]["icon"]=="fingerprint"))' "$ROOT/system/usr/share/simurvan/actions.json"
check "0325: the menu opens the room" grep -qF 'else if (kind === "shell" && name === "fingerprint") Fingerprint.open();' "$ROOT/shell/services/Menu.qml"
check "0325: enrolment through fprintd-enroll, its lines read one by one" \
    bash -c 'grep -qF "[\"fprintd-enroll\", \"-f\", root.finger]" "$1" && grep -qF "SplitParser" "$1"' _ "$S"
check "0325: ... each line a step of the room" has "$S" 'root.dispatch({ kind: "line", line: line });'
check "0325: the print is taken away with fprintd-delete, that finger only" grep -qF '["fprintd-delete", root.user, "-f", root.finger]' "$S"
check "0325: the room is the whole screen over the veiled desktop, like the Themes room" \
    bash -c 'grep -qF "WlrLayershell.namespace: \"simurvan-fingerprint\"" "$1" && grep -qF "WlrLayer.Overlay" "$1" && grep -qF "Theme.dark ? 0.78 : 0.72" "$1"' _ "$R"
check "0325: the room takes the keyboard only while open; Esc leaves, Enter sets, R reads again" \
    bash -c 'grep -qF "WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" "$1" && grep -qF "Keys.onEscapePressed: Fingerprint.cancel()" "$1" && grep -qF "Fingerprint.set()" "$1" && grep -qF "Qt.Key_R" "$1"' _ "$R"
check "0325: Set and Read again, side by side, once the print is read" \
    bash -c 'grep -qF "text: \"Read again\"" "$1" && grep -qF "text: \"Set\"" "$1" && grep -qF "visible: Fingerprint.canSet" "$1" && grep -qF "opacity: Fingerprint.canAgain ? 1 : 0" "$1"' _ "$R"
check "0325 (#382): every change of the room goes through step(); only its actions run" \
    bash -c 'grep -qF "const r = Logic.step(was, ev, root.steps);" "$1" && [ "$(grep -c "root.room = " "$1")" -eq 1 ] && ! grep -qE "root\.(state|done|why|finger) = " "$1"' _ "$S"
check "0325 (#382): a removal reports whether the print is gone" has "$S" 'onExited: code => root.dispatch({ kind: "removed", ok: code === 0 })'
check "0325 (#382): a new reading starts only after the one before has ended" \
    bash -c 'grep -qF "root.enrolNext = true;" "$1" && grep -qF "if (root.enrolNext) {" "$1"' _ "$S"
check "0325 (#382): the fingers are read again after the last change, even when asked mid-read" grep -qF 'root.listNext = true;' "$S"
check "0325 (Greptile on #382): reduced motion: no breathing, no fades, a steady half light" \
    bash -c 'grep -qF "running: part.waiting && !Theme.reducedMotion" "$1" && [ "$(grep -c "enabled: !Theme.reducedMotion" "$1")" -ge 2 ] && grep -qF "waiting && Theme.reducedMotion ? 0.5 : 0" "$1" && grep -qF "enabled: !Theme.reducedMotion" "$2"' _ "$ROOT/shell/components/FingerprintPrint.qml" "$R"
check "0325: the print lights part by part in the accent, the next part glowing softly" \
    bash -c 'grep -qF "import \"FingerprintPrint.js\" as Print" "$1" && grep -qF "OpacityAnimator" "$1" && grep -qF "ColorAnimation" "$1" && grep -qF "Theme.accent" "$1"' _ "$ROOT/shell/components/FingerprintPrint.qml"
check "0325 (CodeRabbit on #382): the room's buttons never keep the keyboard; Enter is always Set" \
    bash -c '[ "$(grep -c "activeFocusOnTab: false" "$1")" -eq 2 ] && [ "$(grep -c "keys.forceActiveFocus();" "$1")" -eq 2 ]' _ "$R"
check "0325 (CodeRabbit on #382): the room reads the list it chooses from, a failed list keeps the fingers known" \
    bash -c 'grep -qF "if (root.listNext) {" "$1" && grep -qF "if (ok)" "$1" && grep -qF "root.enrolled = set;" "$1" && ! grep -qF "Logic.nextFinger" "$1"' _ "$S"
check "0325: the notification names the finger the print was for, read before the step" grep -qF 'Logic.fingerName(was.finger)' "$S"
check "0325: any other surface opening closes the room, as the Themes room (one rule for both; ADR 0341: the Shelf too; ADR 0405: the wallpaper changer too)" \
    bash -c 'grep -qF "onLauncherOpenChanged: { if (launcherOpen) closeRooms();" "$1" && grep -qF "onBarModeChanged: if (barMode) closeRooms()" "$1" && grep -qF "onSwitcherChanged: if (switcher) closeRooms()" "$1" && grep -qF "onPageChanged: if (page !== \"\") closeRooms()" "$1" && tr -s " \n" " " <"$1" | grep -qF "function closeRooms() { root.themesOpen = false; root.fingerprintOpen = false; root.shelfOpen = false; root.shelfByKey = false; root.wallpapersOpen = false; }"' _ "$ROOT/shell/services/Ui.qml"
check "0325: the Themes room closes the Fingerprint room" bash -c 'tr -s " \n" " " <"$1" | grep -qF "function themes() { root.fingerprintOpen = false;"' _ "$ROOT/shell/services/Ui.qml"
check "0325: the room is made on every screen" grep -qF 'FingerprintRoom {}' "$ROOT/shell/shell.qml"
check "0325: the fingerprint glyph is drawn" grep -q '"fingerprint": "M' "$ROOT/shell/components/Icons.js"
check "0325: fprintd comes on the medium (ADR 0324)" \
    bash -c 'grep -qF "\"fprintd\"," "$1" && grep -qP "^fprintd-enroll\tfprintd\tfprintd$" "$2"' _ "$ROOT/crates/simurvan-system/src/baseline.rs" "$ROOT/packaging/programs.tsv"

printf 'shell fingerprint: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
