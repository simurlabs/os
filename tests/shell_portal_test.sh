#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# Sign-in pages and the Wi-Fi band (ADR 0331). The decisions are plain
# JavaScript (shell/services/PortalLogic.js) run with node: what the
# connectivity word means, the one notice per join (keyed by the
# connection's UUID), when the sign-in sheet opens and closes, which bands
# are offered and what pin is written. The service, the panel, the sheet's
# own process, NetworkManager's configuration, the window rule and the
# package are checked to do what the record says. `simurvan net portal`
# and `simurvan net band` are tested by cargo (net.rs). Needs node and
# python3; NetworkManager for its own parser, else that part is skipped.
# No display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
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

L=$ROOT/shell/services/PortalLogic.js
S=$ROOT/shell/services/Portal.qml
N=$ROOT/shell/services/Net.qml
P=$ROOT/shell/panels/wifi/WifiPage.qml
R=$ROOT/shell/panels/wifi/WifiRow.qml
C=$ROOT/shell/panels/wifi/SignInCard.qml
B=$ROOT/shell/panels/wifi/BandChoice.qml
W=$ROOT/shell/signin/SignIn.qml
V=$ROOT/shell/signin/SignInPage.qml
NM=$ROOT/system/usr/lib/NetworkManager/conf.d/50-simurvan-connectivity.conf
H=$ROOT/system/usr/share/simurvan/hypr/rules.lua

tally < <(node - "$L" <<'EOF'
const fs = require("fs"), vm = require("vm");
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read " + process.argv[2]); process.exit(0); }
const ctx = { console };
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx); }
catch (e) { console.log("FAIL cannot load: " + e); process.exit(0); }
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
// A check that throws is one failed check, never a silent pass that skips
// the rest.
try {
const { word, initial, step, needsSignIn, place, secure, parseProbe, strength, bandReading, bandOptions, bandNote, bandArg } = ctx;
const kinds = r => r.effects.map(e => e.kind).join();
// Runs events from a model, the effects of each kept in order.
const run = (m, evs) => { let all = []; for (const ev of evs) { const r = step(m, ev); m = r.model; all = all.concat(r.effects); } return { model: m, effects: all }; };
const probe = { uuid: "u1", check_uri: "http://check.example/nm", landed: "http://portal.hotel.example/login?x=1", secure: false };

ok("NetworkManager's connectivity numbers are words; anything else is unknown", word(0) === "unknown" && word(1) === "none" && word(2) === "portal" && word(3) === "limited" && word(4) === "full" && word(9) === "unknown" && word(undefined) === "unknown");
const m0 = initial(true);
ok("it starts knowing nothing, the check on, no sheet", m0.connectivity === "unknown" && m0.checking && !m0.sheet && !m0.signedIn && m0.noticed === "" && !needsSignIn(m0));

let r = run(m0, [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }]);
ok("a portal on a joined network: the page's address is asked for once", kinds(r) === "probe" && r.model.probing && needsSignIn(r.model));
ok("asked again while asking: not twice", kinds(step(r.model, { type: "connectivity", value: "portal" })) === "");
r = run(r.model, [{ type: "probed", ssid: "Hotel", probe }]);
ok("the answer: one notice for this join, keyed by the connection", kinds(r) === "notify" && r.effects[0].ssid === "Hotel" && r.model.noticed === "u1" && r.model.landed === probe.landed && r.model.checkUri === probe.check_uri);
let again = run(r.model, [{ type: "connectivity", value: "limited" }, { type: "connectivity", value: "portal" }, { type: "probed", ssid: "Hotel", probe }]);
ok("the word flapping on the same join: no second notice", again.effects.filter(e => e.kind === "notify").length === 0);
let rejoin = run(r.model, [{ type: "network", ssid: "" }, { type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "probed", ssid: "Hotel", probe }]);
ok("left and joined again: a new join, one new notice", rejoin.effects.filter(e => e.kind === "notify").length === 1);
const cafe = run(r.model, [{ type: "network", ssid: "Cafe" }, { type: "connectivity", value: "portal" }]);
const late = step(cafe.model, { type: "probed", ssid: "Hotel", probe });
ok("another network: asked about anew; a late answer for the one before is dropped and this one asked again", kinds(cafe) === "probe" && kinds(late) === "probe" && late.model.landed === "" && late.model.noticed === "" && late.model.probing);
ok("no answer from the probe: no notice, nothing guessed", kinds(run(m0, [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "probed", ssid: "Hotel", probe: null }])) === "probe" && run(m0, [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "probed", ssid: "Hotel", probe: null }]).model.landed === "");

let o = step(r.model, { type: "open" });
ok("Sign in opens the sheet on NetworkManager's own check address, for this network", kinds(o) === "launch" && o.effects[0].url === probe.check_uri && o.effects[0].ssid === "Hotel" && o.model.sheet);
ok("Sign in again while it is open: one sheet", kinds(step(o.model, { type: "open" })) === "");
const early = run(m0, [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "open" }]);
ok("Sign in before the address is known: opens once it is", kinds(early) === "probe" && !early.model.sheet && kinds(step(early.model, { type: "probed", ssid: "Hotel", probe })) === "notify,launch");
const blind = run(m0, [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "open" }, { type: "probed", ssid: "Hotel", probe: null }]);
ok("Sign in asked but the address cannot be learned: says the page did not open, waits for no answer", kinds(blind) === "probe,failed" && !blind.model.wantOpen && !blind.model.sheet);
ok("no sign-in asked: Sign in does nothing", kinds(step(initial(true), { type: "open" })) === "" && kinds(step(run(m0, [{ type: "network", ssid: "Home" }, { type: "connectivity", value: "full" }]).model, { type: "open" })) === "");

let full = step(o.model, { type: "connectivity", value: "full" });
ok("the internet answers: the sheet closes itself and it is said once", kinds(full) === "close" && !full.model.sheet && full.model.signedIn);
ok("said, it is not said again", !step(full.model, { type: "seen" }).model.signedIn);
ok("the sheet closed by the shell: its exit is not a cancel or a failure", kinds(step(full.model, { type: "exited", code: 143 })) === "");
ok("signed in without the sheet (on another device, or the page's own timer): said too", step(r.model, { type: "connectivity", value: "full" }).model.signedIn);
ok("full from the start is not a sign-in", !run(m0, [{ type: "network", ssid: "Home" }, { type: "connectivity", value: "full" }]).model.signedIn);

ok("Done (0): the sheet goes and the system asks again now", kinds(step(o.model, { type: "exited", code: 0 })) === "recheck" && !step(o.model, { type: "exited", code: 0 }).model.sheet);
ok("Cancel or Esc (1): the sheet goes, nothing else", kinds(step(o.model, { type: "exited", code: 1 })) === "" && !step(o.model, { type: "exited", code: 1 }).model.sheet);
ok("the page could not open (3, or anything else): said", kinds(step(o.model, { type: "exited", code: 3 })) === "failed" && kinds(step(o.model, { type: "exited", code: 2 })) === "failed");
ok("the network left with the sheet open: closed", kinds(step(o.model, { type: "network", ssid: "" })) === "close" && kinds(step(o.model, { type: "connectivity", value: "none" })) === "close");

let off = step(o.model, { type: "check", on: false });
ok("the check turned off: NetworkManager told, the sheet closed, no sign-in asked", kinds(off) === "setCheck,close" && off.effects[0].on === false && !needsSignIn(off.model) && !off.model.sheet);
ok("off, a portal word changes nothing", kinds(step(initial(false), { type: "network", ssid: "Hotel" })) === "" && kinds(run(initial(false), [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }])) === "");
ok("turned back on: told, and a portal already there is asked about", kinds(run(initial(false), [{ type: "network", ssid: "Hotel" }, { type: "connectivity", value: "portal" }, { type: "check", on: true }])) === "setCheck,probe");
ok("the switch moved elsewhere (NetworkManager's own word): followed, not written back", kinds(step(o.model, { type: "checkSaid", on: false })) === "close" && !step(o.model, { type: "checkSaid", on: false }).model.checking);
ok("a step never changes the model it was given", (() => { const a = initial(true); step(a, { type: "network", ssid: "X" }); return a.ssid === ""; })());

ok("the page's address as people read it: no scheme, no query, no trailing slash", place("http://portal.hotel.example/login?x=1") === "portal.hotel.example/login" && place("https://wifi.cafe.example/") === "wifi.cafe.example" && place("") === "" && place("http://10.0.0.1:8080/a#b") === "10.0.0.1:8080/a");
ok("only https is encrypted", !secure("http://a.example") && secure("https://a.example") && !secure(""));
ok("the probe's answer read, a bad one is none", parseProbe(JSON.stringify(probe)).uuid === "u1" && parseProbe("nope") === null && parseProbe("{}") === null && parseProbe('{"uuid":"u","check_uri":""}') === null && parseProbe("null") === null);

ok("strength in words, the bar's own steps", strength(88) === "strong" && strength(67) === "strong" && strength(50) === "fair" && strength(34) === "fair" && strength(10) === "weak");
ok("the band in use read quietly: band, channel, strength", bandReading("5 GHz", 36, 88) === "5 GHz · channel 36 · strong" && bandReading("6 GHz", 0, 20) === "6 GHz · weak" && bandReading("", 0, 0) === "");
let b = bandOptions(["2.4", "5", "6"], ["2.4", "5", "6"], "auto");
ok("offered: Auto and the bands both the card and the network have, never 6 GHz", b.map(x => x.id).join() === "auto,2.4,5" && b[1].label === "2.4 GHz" && b[2].label === "5 GHz" && b[0].label === "Auto");
ok("a band the card or the network lacks is not offered; one band left, no choice", bandOptions(["2.4", "5"], ["5"], "auto").length === 0 && bandOptions(["2.4"], ["2.4", "5"], "auto").length === 0 && bandOptions([], [], "auto").length === 0);
ok("a pinned band stays a choice even out of reach, so it can be undone", bandOptions(["2.4", "5"], ["2.4"], "5").map(x => x.id).join() === "auto,2.4,5" && bandOptions(null, undefined, "5").map(x => x.id).join() === "auto,5");
ok("a pin read as 6 GHz or garbage is Auto", bandOptions(["2.4", "5"], ["2.4", "5"], "6").map(x => x.id).join() === "auto,2.4,5");
ok("what each choice means, in one line", bandNote("auto") === "Joins the best band as you move." && bandNote("5") === "Stays on 5 GHz, even where another band is stronger." && bandNote("2.4") === "Stays on 2.4 GHz, even where another band is stronger." && bandNote("6") === "Joins the best band as you move.");
ok("the pin written: auto, 2.4 or 5 only", bandArg("auto") === "auto" && bandArg("2.4") === "2.4" && bandArg("5") === "5" && bandArg("6") === "" && bandArg("a") === "" && bandArg(undefined) === "");
} catch (e) { console.log("FAIL threw: " + e); }
EOF
)

# The service: the one source of truth.
check "one service holds it: Networking's word and switch in, the logic's step, its effects run" bash -c 'grep -qF "import \"PortalLogic.js\" as Logic" "$1" && grep -qF "Logic.word(Networking.connectivity)" "$1" && grep -qF "Networking.connectivityCheckEnabled" "$1" && grep -qF "const r = Logic.step(root.model, ev);" "$1" && grep -qF "function run(effects)" "$1"' _ "$S"
check "its effects: the probe, a notice with Sign in, the sheet, closing it, asking again" bash -c 'grep -qF "[\"simurvan\", \"net\", \"portal\"]" "$1" && grep -qF "\"--action=signin=Sign in\"" "$1" && grep -qF "Quickshell.shellPath(\"signin/SignIn.qml\")" "$1" && grep -qF "sheetProc.signal(15)" "$1" && grep -qF "Networking.checkConnectivity()" "$1"' _ "$S"
check "the sheet's process: qml6 with the address, the network and the look; its exit code back" bash -c 'grep -qF "[\"qml6\", Quickshell.shellPath(\"signin/SignIn.qml\"), \"--\", e.url, e.ssid, root.look()]" "$1" && grep -qF "onExited: code => root.send({" "$1"' _ "$S"
check "the panel binds only to the service" bash -c '! grep -qE "Logic\\.|Networking\\.connectivity|PortalLogic" "$1" "$2" "$3" && grep -qF "Portal.needsSignIn" "$1" && grep -qF "Portal.needsSignIn" "$2" && grep -qF "Portal.open()" "$3"' _ "$P" "$R" "$C"
check "the row says Sign in in the accent where its check stands, and opens the sheet" bash -c 'grep -qF "readonly property bool signIn: !!net && !!net.active && Portal.needsSignIn" "$1" && grep -qF "row.signIn && !hover.hovered ? \"Sign in\"" "$1" && grep -qF "!forgetX.visible && !row.signIn" "$1"' _ "$R"
check "the panel: Not online yet in the accent, the readings and tools wait, the card first for the keys" bash -c 'grep -qF "Portal.needsSignIn ? \"Not online yet\" : root.quality.word" "$1" && grep -qF "visible: root.activeNet !== null && Portal.needsSignIn" "$1" && [ "$(grep -cF "visible: root.activeNet !== null && !Portal.needsSignIn" "$1")" -ge 3 ] && grep -qF ": Portal.needsSignIn ? signInCard : radio" "$1"' _ "$P"
check "signed in: said once where the eye is" bash -c 'grep -qF "summary.say(\"Signed in\", " "$1" && grep -qF "Portal.seen()" "$1"' _ "$P"
check "the card: the words, where the page is, an accent Sign in, Enter signs in" bash -c 'grep -qF "text: \"Sign in to use the internet\"" "$1" && grep -qF "text: Portal.place" "$1" && grep -qF "primary: true" "$1" && grep -qF "event.key === Qt.Key_Return" "$1"' _ "$C"
check "Details: the band (Rate replaces Band and Channel) and the switch at its foot" bash -c 'grep -qF "BandChoice {" "$1" && grep -qF "[\"Rate\", Net.link.rate_mbps" "$1" && ! grep -qF "[\"Channel\"," "$1" && ! grep -qF "[\"Band\", Net.link.band" "$1" && grep -qF "text: \"Check for sign-in pages\"" "$1" && grep -qF "text: \"The system asks one fixed address every few minutes.\"" "$1" && grep -qF "on: Portal.checking" "$1" && grep -qF "onToggled: Portal.setChecking(!on)" "$1"' _ "$P"
check "the band control: Segmented, from the logic, written through simurvan net band" bash -c 'grep -qF "Segmented {" "$1" && grep -qF "Logic.bandOptions(" "$2" && grep -qF "Logic.bandNote(" "$2" && grep -qF "[\"simurvan\", \"net\", \"band\", arg]" "$2" && grep -qF "onChosen: id => Net.setBand(id)" "$3"' _ "$B" "$N" "$P"

# The sheet's own process.
check "a separate program: an off-the-record profile, no disk cache, no cookies kept" bash -c 'grep -qF "offTheRecord: true" "$1" && grep -qF "httpCacheType: WebEngineProfile.MemoryHttpCache" "$1" && grep -qF "persistentCookiesPolicy: WebEngineProfile.NoPersistentCookies" "$1"' _ "$V"
check "the sheet is one window: its root is the Window, never an Item the runtime wraps in a second one" bash -c 'grep -qxF "Window {" "$1" && ! grep -qxF "Item {" "$1"' _ "$W"
check "its interface: address, network and look in; 0 Done, 1 Cancel or Esc, 3 no web engine" bash -c 'grep -qF "Qt.application.arguments" "$1" && grep -qF "Qt.exit(0)" "$1" && grep -qF "Qt.exit(1)" "$1" && grep -qF "Qt.exit(3)" "$1" && grep -qF "Qt.createComponent(\"SignInPage.qml\"" "$1"' _ "$W"
check "the sheet says where the page really is, and not encrypted for http" bash -c 'grep -qF "\"Sign in to \" + root.ssid" "$1" && grep -qF "\"· not encrypted\"" "$1" && grep -qF "text: \"Nothing from this page is kept\"" "$1" && grep -qF "onUrlChanged" "$2"' _ "$W" "$V"
check "its window found by its own id: floating, centred, the rest dimmed and kept from the focus" bash -c 'grep -qF "Qt.application.domain = \"signin.simurvan.org\"" "$1" && grep -A9 -F "name = \"simurvan-sign-in\"" "$2" | grep -qF "class = \"^org\\\\.simurvan\\\\.signin\\\\.\"" && grep -A9 -F "name = \"simurvan-sign-in\"" "$2" | grep -qF "dim_around = true" && grep -A9 -F "name = \"simurvan-sign-in\"" "$2" | grep -qF "stay_focused = true"' _ "$W" "$H"
check "no numeric radius and no letter spacing in the new QML" bash -c '! grep -nE "radius: [0-9]|letterSpacing" "$@"' _ "$W" "$V" "$C" "$B"
check "the web engine is installed with the base" bash -c 'grep -qF "\"qt6-webengine\"," "$1"' _ "$ROOT/crates/simurvan-system/src/baseline.rs"

# NetworkManager: the check on by default, at the package's own address.
check "the connectivity check is on in the system image, no address of ours written" bash -c '[ -f "$1" ] && grep -qxF "[connectivity]" "$1" && grep -qxF "enabled=true" "$1" && grep -qxF "interval=300" "$1" && ! grep -qE "^ *uri *=" "$1"' _ "$NM"
nm=$(command -v NetworkManager || true)
if [[ -z $nm ]]; then
    echo "skip NetworkManager's own parser (not installed)"
else
    work=$(mktemp -d "${TMPDIR:-/tmp}/portal.XXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    mkdir -p "$work/sys" "$work/etc"
    : >"$work/NetworkManager.conf"
    # The network package's own file, as it ships one: our file keeps its address.
    printf '[connectivity]\nuri=http://check.example/nm.txt\n' >"$work/sys/20-connectivity.conf"
    [[ -f $NM ]] && cp -- "$NM" "$work/sys/"
    printed() { "$nm" --print-config --config="$work/NetworkManager.conf" --config-dir="$work/etc" --system-config-dir="$work/sys" --intern-config="$work/intern.conf" 2>&1; }
    key() { printed | awk -v k="$1" '/^\[/{s=$0} s=="[connectivity]" && index($0, k"=")==1 {sub(/^[^=]*=/,""); print}'; }
    check "NetworkManager reads the check on, every 300 s, at the package's address" bash -c '[[ $1 == true && $2 == 300 && $3 == http://check.example/nm.txt ]]' _ "$(key enabled)" "$(key interval)" "$(key uri)"
fi

check "the record is written and indexed, and the CHANGELOG says it" bash -c 'ls "$1"/docs/adr/0331-*.md >/dev/null 2>&1 && grep -qF "0331-" "$1/docs/adr/README.md" && grep -qF "ADR 0331" "$1/CHANGELOG.md"' _ "$ROOT"
check "watched from the start: the shell touches Portal when it starts, so a join before the panel opens is said" bash -c 'grep -A40 -F "Component.onCompleted: {" "$1" | grep -qxF "        Portal.checking;"' _ "$ROOT/shell/shell.qml"
check "one surface at a time: the panel closes before the sheet's window comes" bash -c 'grep -A4 -F "function launch(e) {" "$1" | grep -qF "Ui.close();"' _ "$S"
check "a form posted to a new window keeps its body: the request opens in the view, never a fresh load" bash -c 'grep -qF "onNewWindowRequested: request => request.openIn(view)" "$1" && ! grep -qF "request.requestedUrl" "$1"' _ "$V"
check "a band refused says why under the control, only for the network it was asked for, in danger, cleared on the next choice and another network" bash -c 'grep -qF "root.bandFor = root.ssid;" "$1" && grep -A2 -F "onStreamFinished: {" "$1" | grep -qF "if (root.bandFor === root.ssid)" && [ "$(grep -cF "root.bandError = \"\";" "$1")" -ge 2 ] && grep -qF "error: Net.bandError" "$2" && grep -qF "color: root.error !== \"\" ? Theme.danger : Theme.muted" "$3"' _ "$N" "$P" "$B"
check "run by CI (a host file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/shell_portal_test.sh) == *host* ]]' _ "$ROOT"

echo "shell portal: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
