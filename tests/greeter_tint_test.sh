#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# ADR 0358: the login screen follows the chosen theme's accent.
#   - a tiny, root-owned record (/var/lib/simurvan/greeter-accent/accent.json,
#     0644 in a 0755 root directory) is the only thing the greeter reads of
#     a person's choice: two #RRGGBB colours in one fixed line, written by
#     `simurvan theme greeter-accent` (strict hex, contrast guard, atomic)
#     through the narrow pkexec helper bin/greeter-accent, which polkit lets
#     only the active local session run (no password, nothing else)
#   - `simurvan theme apply` (each choice, each login) publishes the worn
#     theme's accent, detached, and only when the record would change: last
#     person who applied or logged in wins
#   - Greeter.qml reads the record once at start (FileView, blockLoading,
#     no watch, no process); missing or invalid: today's saffron exactly
#   - the Simurgh stays a vector: its SVG is recoloured as text and drawn
#     at the screen's own pixels (sourceSize from devicePixelRatio); no
#     raster colourise effect on the mark and no PNG of the mark
#   - the greeter never reads a home
# Needs the binary (SIMURVAN_BIN) and node; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
G=$ROOT/shell/greeter
SYS=$ROOT/system
HELPER=$SYS/usr/share/simurvan/bin/greeter-accent
POLICY=$SYS/usr/share/polkit-1/actions/org.simurvan.greeter-accent.policy
TMPF=$SYS/usr/lib/tmpfiles.d/simurvan-greeter-accent.conf
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
if [[ ! -x $BIN ]]; then
    echo "FAIL: no simurvan binary at $BIN (build it, or set SIMURVAN_BIN)" >&2
    exit 1
fi
command -v node >/dev/null || { echo "missing: node"; exit 1; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# --- the record, written by the binary -----------------------------------
d=$work/greeter-accent
check "the binary writes the record for a readable accent" bash -c '"$1" theme greeter-accent "#7aa2f7" --dir "$2" >/dev/null' _ "$BIN" "$d"
check "the record is one fixed line with the accent kept" \
    grep -qxE '\{"version":1,"accent":"#7AA2F7","light":"#[0-9A-F]{6}"\}' "$d/accent.json"
check "the record is 0644 in a 0755 directory" \
    bash -c '[[ $(stat -c %a "$1/accent.json") == 644 && $(stat -c %a "$1") == 755 ]]' _ "$d"
check "the record is small" bash -c '(( $(stat -c %s "$1/accent.json") <= 128 ))' _ "$d"
check "a dim accent falls back to saffron and gilt" bash -c '
    "$1" theme greeter-accent "#1F3A93" --dir "$2" >/dev/null &&
    grep -qxF "{\"version\":1,\"accent\":\"#D9B66C\",\"light\":\"#F0D79C\"}" "$2/accent.json"' _ "$BIN" "$d"
for bad in 'red' '#12345' '#1234567' '7AA2F7' '#GGGGGG' '--dir=/'; do
    check "a bad accent ($bad) is refused and writes nothing" bash -c '
        ! "$1" theme greeter-accent --dir "$3" -- "$2" 2>/dev/null && [[ ! -e $3 ]]' _ "$BIN" "$bad" "$work/none"
done
check "a good accent after the same options is taken (the refusals above are the colour's)" bash -c '
    "$1" theme greeter-accent --dir "$2" -- "#7AA2F7" >/dev/null && [[ -s $2/accent.json ]]' _ "$BIN" "$work/after-dashes"
check "the greeter-accent command is hidden from help" bash -c '! "$1" theme --help | grep -q greeter-accent' _ "$BIN"

# --- the narrow privileged path -------------------------------------------
check "the helper is a bin/ script (staged 0755)" bash -c '[[ -f $1 ]] && grep -qF "usr/share/simurvan/bin/*) mode=755" "$2/packaging/stage.sh"' _ "$HELPER" "$ROOT"
check "the helper takes exactly one #RRGGBB and nothing else" bash -c '
    grep -qF "[[ \$# -eq 1 && \$1 =~ ^#[0-9A-Fa-f]{6}\$ ]]" "$1" &&
    grep -qF "exec /usr/bin/simurvan theme greeter-accent -- \"\$1\"" "$1"' _ "$HELPER"
check "the helper refuses a bad argument before running anything" bash -c '
    ! bash "$1" "red" 2>/dev/null && ! bash "$1" "#7AA2F7" "#7AA2F7" 2>/dev/null && ! bash "$1" 2>/dev/null' _ "$HELPER"
check "polkit: the action runs only the helper" \
    grep -qF '<annotate key="org.freedesktop.policykit.exec.path">/usr/share/simurvan/bin/greeter-accent</annotate>' "$POLICY"
check "polkit: only the active local session, never any or inactive" bash -c '
    grep -qF "<allow_any>no</allow_any>" "$1" && grep -qF "<allow_inactive>no</allow_inactive>" "$1" &&
    grep -qF "<allow_active>yes</allow_active>" "$1"' _ "$POLICY"
check "polkit: the policy is well-formed XML" python3 -c 'import sys,xml.dom.minidom as m; m.parse(sys.argv[1])' "$POLICY"
check "tmpfiles: the directory is root's, 0755, apart from the greeter's own" \
    grep -qxF 'd /var/lib/simurvan/greeter-accent 0755 root root -' "$TMPF"
check "the package hook never empties the record" bash -c '! grep -q greeter-accent "$1"' _ "$SYS/usr/share/libalpm/hooks/90-simurvan-greeter-cache.hook"

# --- theme apply publishes (detached, only on a change) --------------------
h=$work/home
rt=$work/run
mkdir -p "$h" "$work/pub" "$rt"
# The desktop's cover has gone (the publisher waits for it at a login).
: >"$rt/simurvan-handoff-done"
cat >"$work/pkexec" <<'S'
#!/bin/sh
printf '%s\n' "$@" >>"$PUB_LOG"
S
chmod +x "$work/pkexec"
: >"$work/helper"
run_apply() {
    HOME=$h XDG_CONFIG_HOME=$h/.config XDG_DATA_HOME=$h/.local/share XDG_STATE_HOME=$h/.local/state XDG_RUNTIME_DIR=$rt \
        PUB_LOG=$work/pub.log SIMURVAN_PKEXEC=$work/pkexec SIMURVAN_GREETER_ACCENT_HELPER=$work/helper \
        SIMURVAN_GREETER_ACCENT_DIR=$work/pub "$BIN" theme apply --theme "$1" >/dev/null 2>&1
}
run_apply night
check "theme apply asks the helper through pkexec, without an agent" bash -c '
    for _ in $(seq 1 50); do [[ -s $1 ]] && break; sleep 0.1; done
    [[ $(sed -n 1p "$1") == --disable-internal-agent && $(sed -n 2p "$1") == "$2" ]] &&
    sed -n 3p "$1" | grep -qxE "#[0-9A-F]{6}"' _ "$work/pub.log" "$work/helper"
accent=$(sed -n 3p "$work/pub.log" 2>/dev/null)
"$BIN" theme greeter-accent "${accent:-#D9B66C}" --dir "$work/pub" >/dev/null 2>&1
: >"$work/pub.log"
run_apply night
sleep 0.5
check "the record already says it: nothing is asked" bash -c '[[ ! -s $1 ]]' _ "$work/pub.log"
check "no helper installed: nothing is asked" bash -c '
    XDG_RUNTIME_DIR=$5 HOME=$2 XDG_CONFIG_HOME=$2/.config XDG_STATE_HOME=$2/.local/state XDG_DATA_HOME=$2/.local/share PUB_LOG=$3 \
    SIMURVAN_PKEXEC=$4 SIMURVAN_GREETER_ACCENT_HELPER=$5/missing SIMURVAN_GREETER_ACCENT_DIR=$5/empty \
    "$1" theme apply --theme lapis >/dev/null 2>&1; sleep 0.5; [[ ! -s $3 ]]' _ "$BIN" "$h" "$work/pub.log" "$work/pkexec" "$work"

# Order (CodeRabbit on #417): Lapis is applied, its helper still waiting
# on polkit, then Night, whose accent the record already holds. The last
# choice wins: the one publisher re-reads what is wanted after each
# helper, so the record ends on Night's accent, not Lapis's.
cat >"$work/slow-pkexec" <<S
#!/bin/sh
printf '%s\\n' "\$3" >>"\$PUB_LOG"
sleep 1
exec "$BIN" theme greeter-accent --dir "$work/order" -- "\$3" >/dev/null
S
chmod +x "$work/slow-pkexec"
night=$(HOME=$h "$BIN" theme render quickshell --theme night 2>/dev/null | grep -oE '"accent" *: *"#[0-9A-Fa-f]{6}"' | grep -oE '#[0-9A-Fa-f]{6}' | head -n1)
"$BIN" theme greeter-accent --dir "$work/order" -- "${night:-#D9B66C}" >/dev/null 2>&1
cp "$work/order/accent.json" "$work/night.json"
order_apply() {
    HOME=$h XDG_CONFIG_HOME=$h/.config XDG_DATA_HOME=$h/.local/share XDG_STATE_HOME=$h/.local/state XDG_RUNTIME_DIR=$rt \
        PUB_LOG=$work/order.log SIMURVAN_PKEXEC=$work/slow-pkexec SIMURVAN_GREETER_ACCENT_HELPER=$work/helper \
        SIMURVAN_GREETER_ACCENT_DIR=$work/order "$BIN" theme apply --theme "$1" >/dev/null 2>&1
}
order_apply lapis
sleep 0.3
order_apply night
for _ in $(seq 1 60); do
    cmp -s "$work/order/accent.json" "$work/night.json" && [[ $(wc -l <"$work/order.log" 2>/dev/null || echo 0) -ge 2 ]] && break
    sleep 0.1
done
sleep 0.5
check "the last choice wins over a helper still pending (Night after Lapis)" cmp -s "$work/order/accent.json" "$work/night.json"
check "the publisher is one at a time and stops when the record says the last choice" bash -c '[[ $(wc -l <"$1") -eq 2 ]]' _ "$work/order.log"
check "a login publishes only once the desktop's cover has gone (handoff-done, at most 15 s)" bash -c '
    grep -qF "simurvan-handoff-done" "$1" && grep -qF "HANDOFF_WAIT" "$1"' _ "$ROOT/crates/simurvan-cli/src/main.rs"

# --- the greeter's side ----------------------------------------------------
GQ=$G/Greeter.qml
AR=$G/AccentRecord.qml
SQ=$G/Simurgh.qml
check "the record is read at its fixed path" grep -qF '"/var/lib/simurvan/greeter-accent/accent.json"' "$AR"
check "the record is read once at start: a blocking FileView, never watched" bash -c '
    awk "/id: accentFile/,/^    }/" "$1" | grep -qF "blockLoading: true" &&
    ! grep -q "watchChanges: true" "$1"' _ "$AR"
check "no process and no timer reads the record" bash -c '! grep -qE "Process|Timer|execDetached" "$1"' _ "$AR"
check "the screen's colours come from Z.tint of the record" grep -qF 'Z.tint(accentFile.text())' "$AR"
check "the SVGs are read only when tinted, and an SVG that does not take the fill leaves it untinted" bash -c '
    [[ $(grep -c "path: record.asked.tinted ? Quickshell.shellPath(\"greeter/art/" "$1") -eq 2 ]] &&
    grep -qF "return b !== \"\" && g !== \"\" ? { tint: t, bird: b, gilt: g } : plain;" "$1"' _ "$AR"
check "the login screen uses the record" bash -c 'grep -qF "AccentRecord { id: accent }" "$1" && grep -qF "readonly property var marks: accent.marks" "$1"' _ "$GQ"
check "a tinted screen has no hour light (the bird is the accent)" grep -qF 'light = root.tint.tinted ? null : Z.hourLight(' "$GQ"
check "the bird, its field and the cover's pictures get the tint" bash -c '
    grep -qF "tint: root.tint" "$1" && [[ $(grep -cF "tint: root.tint" "$1") -ge 3 ]]' _ "$GQ"
check "the desktop's drawn cover reads the same record" bash -c '
    grep -qF "AccentRecord { id: accent }" "$1" && grep -qF "tint: accent.marks.tint" "$1"' _ "$G/HandoffCover.qml"
check "a halo that cannot load never holds the cover's pictures (CodeRabbit on #417)" bash -c '
    grep -qF "readonly property bool ready: !tint.tinted || haloDone || haloProbe.status === Image.Error" "$1"' _ "$SQ"
check "at logout the desktop's cover reads the record again; a picture of another tint is not shown" bash -c '
    grep -qF "accent.reload();" "$1" && grep -qF "stale: accent.moved" "$1" &&
    grep -qF "readonly property bool shown: primary && !stale &&" "$2" && ! grep -q "reload" "$3"' _ "$G/HandoffCover.qml" "$G/CoverFace.qml" "$GQ"
check "the cover's pictures wait for a tinted halo to be painted" bash -c '
    grep -qF "if (started || !ready ||" "$1" && grep -qF "onReadyChanged: Qt.callLater(make)" "$1"' _ "$G/CoverGrab.qml"
check "the line keeps art/line.png when untinted, a gradient of the accent when tinted" bash -c '
    grep -qF "source: line.tinted ? \"\" : line.picture" "$1" && grep -qF "orientation: Gradient.Horizontal" "$1" &&
    [[ $(grep -c "Line {" "$2") -eq 2 && $(grep -c "Line {" "$3") -eq 2 ]] && ! grep -qF "art/line.png" "$2" "$3"' _ "$G/Line.qml" "$G/Hairline.qml" "$G/CoverScene.qml"
check "the palette is one: Rust's saffron, gilt and night are Zafaran.js's" bash -c '
    for c in "night:1A,1D,24" "saffron:D9,B6,6C" "gilt:F0,D7,9C"; do
        n=${c%%:*}
        v=${c#*:}
        IFS=, read -r r g b <<<"$v"
        grep -qE "^var $n = \"#$r$g$b\";" "$1" || exit 1
        grep -qiF "Rgb(0x$r, 0x$g, 0x$b)" "$2" || exit 1
    done' _ "$G/Zafaran.js" "$ROOT/crates/simurvan-theme/src/greeter_accent.rs"
check "the greeter never reads a home" bash -c '
    ! grep -nE "/home/|~/|\\bHOME\\b|XDG_CONFIG_HOME|XDG_STATE_HOME|\\.config/simurvan" "$1"/*.qml "$1"/*.js "$2"' _ "$G" "$ROOT/shell/greeter.qml"

# --- the mark stays a vector ------------------------------------------------
check "the mark is drawn at the screen's own pixels (devicePixelRatio)" bash -c '
    grep -qF "Qt.size(Math.ceil(width * Screen.devicePixelRatio), Math.ceil(height * Screen.devicePixelRatio))" "$1" &&
    [[ $(grep -c "sourceSize: bird.pixels" "$1") -ge 3 ]]' _ "$SQ"
check "the mark's images are SVG only (art/*.svg or a recoloured SVG)" bash -c '
    grep -nE "source: .*simurgh|source: .*gilt|source: bird\.(mark|giltMark)" "$1" | grep -vqE "\.svg|bird\.(mark|giltMark)" && exit 1
    grep -qF "property string mark: \"art/simurgh.svg\"" "$1" && grep -qF "property string giltMark: \"art/gilt.svg\"" "$1"' _ "$SQ"
check "no PNG of the mark is shipped" bash -c '! ls "$1"/art | grep -qE "^(simurgh|gilt).*\.png$"' _ "$G"
check "no raster colourise effect anywhere on the greeter" bash -c '
    ! grep -nE "MultiEffect|ColorOverlay|Colorize|GraphicalEffects|colorization" "$1"/*.qml' _ "$G"
check "the recoloured SVG is a data: URL of the SVG itself" grep -qF '"data:image/svg+xml;base64," + Qt.btoa(' "$G/Zafaran.js"

# --- Zafaran.js: tint() and recolour(), with node ---------------------------
node - "$G/Zafaran.js" <<'EOF'
const fs = require("fs"), vm = require("vm");
const src = fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*$/m, "");
const ctx = { Qt: { btoa: s => Buffer.from(s, "latin1").toString("base64") } };
vm.createContext(ctx);
let pass = 0, fail = 0;
const ok = (n, c) => { if (c) pass++; else { fail++; console.log("FAIL " + n); } };
try { vm.runInContext(src, ctx); } catch (e) { console.log("FAIL cannot load: " + e); process.exit(1); }
const T = s => vm.runInContext("tint(" + JSON.stringify(s) + ")", ctx);
const R = (svg, a, b) => vm.runInContext("recolour(" + JSON.stringify(svg) + "," + JSON.stringify(a) + "," + JSON.stringify(b) + ")", ctx);
const good = '{"version":1,"accent":"#7AA2F7","light":"#DDE6FD"}\n';
const t = T(good);
ok("a good record tints", t.tinted && t.accent === "#7AA2F7" && t.light === "#DDE6FD");
for (const bad of ["", "{}", "garbage", good.replace("1,", "2,"), good.replace("#7AA2F7", "#7aa2f7"),
                   good.replace("#7AA2F7", "url(x)"), good + "x".repeat(200), null, undefined]) {
    const b = T(bad);
    ok("fallback for " + JSON.stringify(bad), !b.tinted && b.accent === "#D9B66C" && b.light === "#F0D79C");
}
const saff = T('{"version":1,"accent":"#D9B66C","light":"#F0D79C"}\n');
ok("saffron is today's look, untinted", !saff.tinted);
const svg = '<svg><path fill="#D9B66C" d="M0 0"/></svg>';
const u = R(svg, "#D9B66C", "#7AA2F7");
ok("recolour gives an SVG data URL", u.startsWith("data:image/svg+xml;base64,"));
const back = Buffer.from(u.split(",")[1], "base64").toString("latin1");
ok("only the fill changes", back === svg.replace("#D9B66C", "#7AA2F7"));
ok("an SVG without that fill gives no URL", R("<svg/>", "#D9B66C", "#7AA2F7") === "");
ok("a bad colour gives no URL", R(svg, "#D9B66C", "red\"/><x") === "");
console.log("zafaran tint: " + pass + " passed, " + fail + " failed");
process.exit(fail ? 1 : 0);
EOF
check "Zafaran.js tint/recolour (node)" test $? -eq 0

# --- wired into CI ------------------------------------------------------------
check "CI runs this test with the binary (an Arch file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/greeter_tint_test.sh) == *arch* ]]' _ "$ROOT"

echo "greeter_tint: $PASS passed, $FAIL failed"
((FAIL == 0))
