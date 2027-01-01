#!/usr/bin/env bash
# simurvan:lane host arch
# simurvan:exclusive
# shellcheck disable=SC2016  # literal $ in the node script
# ADR 0355: moving backgrounds.
#   1. The decision, under node: shell/services/MotionLogic.js decide()
#      against tests/data/motion_decide.json, the table the Rust
#      motion::decide is held to too (one rule, two languages); films on
#      battery, coverage, stems, the films chosen for a picture, pacing.
#   2. The built-in manifests: valid JSON, Saman's mapping (lapis →
#      lajvard-night, porcelain → chini-tiles, night → abrisham-silk), every
#      shader id has its .frag, and (when qsb is here) every .frag builds.
#   3. Films through the binary (SIMURVAN_BIN, when built): a theme of
#      one's own with intro.mp4/loop.webm, a stem-matched film and an
#      explicit manifest, rendered for the shell.
#   4. The wiring, read as text: Timer pacing (no NumberAnimation on the
#      time), layer.textureSize, the still fallback, the pause bindings,
#      QtMultimedia only through a Loader, the still cache path.
#   5. Packaging: each theme's folder whole (ADR 0400) and .qsb installed, qsb required by the
#      package, QtMultimedia in the base set.
#   6. The cost (ADR 0363): each loop's own frames a second, the intro
#      paced faster, the picture under an opaque moving layer not drawn,
#      no layer at full size, windows over 85 % freeze it, the still's
#      grab tried a bounded number of times, and the bench script.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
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
LOGIC=$ROOT/shell/services/MotionLogic.js
TABLE=$ROOT/tests/data/motion_decide.json

# ---- 1. The decision, under node ------------------------------------
tally < <(node - "$LOGIC" "$TABLE" <<'EOF'
const fs = require("fs"), vm = require("vm");
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read MotionLogic.js"); process.exit(0); }
const ctx = {};
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), ctx); }
catch (e) { console.log("FAIL cannot load MotionLogic.js: " + e); process.exit(0); }
const t = JSON.parse(fs.readFileSync(process.argv[3], "utf8"));
ok("the table has its cases", t.cases.length >= 15);
for (const c of t.cases) {
    const got = ctx.decide(c.prefs || t.prefs, c.input);
    const w = c.want;
    let same = got.mode === w.mode;
    if (same && w.mode === "moving")
        same = got.fps === w.fps && Math.abs(got.scale - w.scale) < 1e-9;
    ok("table: " + c.name + " (got " + JSON.stringify(got) + ")", same);
}
const P = ctx.prefs({});
ok("defaults: 15 fps, 1/2, battery 5 fps 1/3, still under 20",
   P.fps === 15 && P.scale === 0.5 && P.battery_fps === 5 && Math.abs(P.battery_scale - 1 / 3) < 1e-9 && P.still_below_percent === 20);
ok("fps held to 30 at most", ctx.prefs({ fps: 60 }).fps === 30);
ok("Chini's 0.75 kept", ctx.prefs({ scale: 0.75 }).scale === 0.75);
// Films on battery show their still; on mains they play; frozen stays.
const bat = { on_battery: true, battery_percent: 80 };
ok("a film on battery: still", ctx.forFilm(ctx.decide(P, bat), bat).mode === "still");
ok("a film on mains: moving", ctx.forFilm(ctx.decide(P, {}), {}).mode === "moving");
const full = { on_battery: true, battery_percent: 80, battery_full_motion: true };
ok("a film on battery with Reduce on battery off: moving", ctx.forFilm(ctx.decide(P, full), full).mode === "moving");
ok("a covered film: frozen", ctx.forFilm(ctx.decide(P, { covered: true }), {}).mode === "frozen");
// Coverage: tiled windows over 97 % of the screen cover it.
ok("coverage: two halves cover", ctx.covered(false, [{ x: 0, y: 0, w: 960, h: 1080 }, { x: 960, y: 0, w: 960, h: 1080 }], 1920, 1080));
ok("coverage: gaps of 10 px still cover", ctx.covered(false, [{ x: 10, y: 10, w: 1900, h: 1060 }], 1920, 1080));
ok("coverage: one half does not", !ctx.covered(false, [{ x: 0, y: 0, w: 960, h: 1080 }], 1920, 1080));
ok("coverage: fullscreen covers", ctx.covered(true, [], 1920, 1080));
ok("coverage: clipped to the screen", ctx.coverage([{ x: -100, y: -100, w: 5000, h: 5000 }], 1920, 1080) === 1);
ok("coverage: no screen size is 0", ctx.coverage([{ x: 0, y: 0, w: 10, h: 10 }], 0, 0) === 0);
// Stems as the backend names them.
ok("stem: 1-forest.jpg is forest", ctx.stem("/x/wallpapers/1-forest.jpg") === "forest");
ok("stem: 12-sea-cliff.jpg is sea-cliff", ctx.stem("/x/12-sea-cliff.jpg") === "sea-cliff");
ok("stem: an installed forest.jpg is forest", ctx.stem("/usr/share/simurvan/wallpapers/forest.jpg") === "forest");
ok("stem: 2-sea.png is sea (ADR 0421)", ctx.stem("/x/wallpapers/2-sea.png") === "sea");
ok("stem: 3-dune.webp is dune (ADR 0421)", ctx.stem("/x/wallpapers/3-dune.webp") === "dune");
// The films chosen for the picture shown.
const bg = { kind: "video", picture: "/t/wallpapers/2-sea.jpg", films: { intro: "/t/intro.mp4", loop: "/t/loop.mp4" },
             films_by_stem: { forest: { intro: "", loop: "/t/backgrounds/loops/forest.mp4" } } };
ok("films: the picture's own first", ctx.films(bg, "/t/wallpapers/1-forest.jpg").loop === "/t/backgrounds/loops/forest.mp4");
ok("films: ... its intro only when it has one", ctx.films(bg, "/t/wallpapers/1-forest.jpg").intro === "");
ok("films: else the theme's own, over the theme's own picture", ctx.films(bg, "/t/wallpapers/2-sea.jpg").intro === "/t/intro.mp4");
// ADR 0414 (Saman, 2027-01-01, on his own Tokyo Night with loop.mp4 in
// its folder): the theme's own film or shader plays over the theme's own
// picture alone. A picture the person chose or is trying on, another of
// the theme's or one of their own, is shown still, never covered by it.
const mine = { kind: "video", picture: "/h/themes/tokyo-night/wallpapers/1-moonlit-canal.jpg",
               films: { intro: "/h/themes/tokyo-night/intro.mp4", loop: "/h/themes/tokyo-night/loop.mp4" },
               films_by_stem: { "lantern-lane": { intro: "", loop: "/h/themes/tokyo-night/backgrounds/loops/lantern-lane.mp4" } } };
ok("chosen: the theme's film plays over its own picture", (ctx.films(mine, mine.picture) || {}).loop === "/h/themes/tokyo-night/loop.mp4");
ok("chosen: ... and when no picture is named (the theme's own)", (ctx.films(mine, "") || {}).loop === "/h/themes/tokyo-night/loop.mp4");
ok("chosen: another of the theme's pictures is not covered by the theme's film", ctx.films(mine, "/h/themes/tokyo-night/wallpapers/3-snow-gate.jpg") === null);
ok("chosen: ... it is drawn still", ctx.kind(mine, "/h/themes/tokyo-night/wallpapers/3-snow-gate.jpg") === "still");
ok("chosen: one's own picture is drawn still", ctx.kind(mine, "/h/Pictures/Wallpapers/sea.jpg") === "still");
ok("chosen: a picture's own film still plays", (ctx.films(mine, "/h/themes/tokyo-night/wallpapers/4-lantern-lane.jpg") || {}).loop === "/h/themes/tokyo-night/backgrounds/loops/lantern-lane.mp4");
ok("chosen: ... as a film", ctx.kind(mine, "/h/themes/tokyo-night/wallpapers/4-lantern-lane.jpg") === "video");
const shaderTheme = { kind: "shader", shader: "lajvard-night", picture: "/usr/share/simurvan/themes/lapis/wallpapers/1-lapis.jpg" };
ok("chosen: a shader plays over the theme's own picture", ctx.kind(shaderTheme, shaderTheme.picture) === "shader");
ok("chosen: ... never over a chosen picture", ctx.kind(shaderTheme, "/h/Pictures/Wallpapers/sea.jpg") === "still");
ok("chosen: ... nor over another theme's picture", ctx.kind(shaderTheme, "/usr/share/simurvan/themes/dawn/wallpapers/1-dawn.jpg") === "still");
// Greptile on #508: a theme file written before the plan named its
// picture (no background.picture, until the theme is applied again) takes
// the theme's picture the shell already has (Theme.wallpaper), so its own
// film and shader keep playing over it, and still never over another.
const older = { kind: "video", films: { intro: "", loop: "/t/loop.mp4" }, films_by_stem: {} };
ok("older file: the theme's film plays over the theme's picture", (ctx.films(older, "/t/wallpapers/1-canal.jpg", "/t/wallpapers/1-canal.jpg") || {}).loop === "/t/loop.mp4");
ok("older file: ... never over another", ctx.films(older, "/t/wallpapers/3-snow-gate.jpg", "/t/wallpapers/1-canal.jpg") === null);
ok("older file: a shader plays over the theme's picture", ctx.kind({ kind: "shader", shader: "lajvard-night" }, "/t/1.jpg", "/t/1.jpg") === "shader");
ok("older file: ... never over another", ctx.kind({ kind: "shader", shader: "lajvard-night" }, "/t/2.jpg", "/t/1.jpg") === "still");
ok("older file: the plan's own picture wins over the one passed", ctx.kind(shaderTheme, shaderTheme.picture, "/t/other.jpg") === "shader");
ok("chosen: a shader theme with no picture plays over its colour", ctx.kind({ kind: "shader", shader: "lajvard-night", picture: "" }, "") === "shader");
// CodeRabbit on #416: a stem that names an inherited property (constructor,
// toString, __proto__) is no film of its own; the theme's own plays, as
// background::Plan::films_for chooses.
const parsed = JSON.parse(JSON.stringify(bg));
ok("films: a picture named constructor plays the theme's own", (ctx.films(Object.assign({}, parsed, { picture: "/t/wallpapers/2-constructor.jpg" }), "/t/wallpapers/2-constructor.jpg") || {}).loop === "/t/loop.mp4");
ok("films: ... and toString too", (ctx.films(Object.assign({}, parsed, { picture: "/t/wallpapers/toString.jpg" }), "/t/wallpapers/toString.jpg") || {}).loop === "/t/loop.mp4");
ok("films: ... and __proto__ too", (ctx.films(Object.assign({}, parsed, { picture: "/t/wallpapers/__proto__.jpg" }), "/t/wallpapers/__proto__.jpg") || {}).loop === "/t/loop.mp4");
ok("films: none for a shader", ctx.films({ kind: "shader", shader: "chini-tiles" }, "") === null);
// CodeRabbit on #421: what a film does when it reaches its end. An intro
// with a loop goes on to the loop; an intro with no loop has ended, and
// the film then steps aside so the picture under it shows (Qt clears the
// video at its end, and the picture is not drawn while a film covers it).
ok("film end: an intro with a loop goes on to it", typeof ctx.filmEnd === "function" && ctx.filmEnd(true, "/t/loop.mp4") === "loop");
ok("film end: an intro with no loop has ended", typeof ctx.filmEnd === "function" && ctx.filmEnd(true, "") === "ended");
ok("film end: a loop goes on", typeof ctx.filmEnd === "function" && ctx.filmEnd(false, "/t/loop.mp4") === "");
ok("kind: video with no film for this picture and none of its own is still",
   ctx.kind({ kind: "video", films: { intro: "", loop: "" }, films_by_stem: { sea: { loop: "/s.mp4" } } }, "/t/1-forest.jpg") === "still");
ok("kind: shader", ctx.kind({ kind: "shader", shader: "lajvard-night" }, "") === "shader");
ok("kind: nothing is still", ctx.kind(undefined, "") === "still");
// Intro and pacing.
ok("intro: half way", Math.abs(ctx.introAt(1.2, 2.4) - 0.5) < 1e-9);
ok("intro: none is done at once", ctx.introAt(0, 0) === 1);
// Greptile on #415: intro style "none" skips the intro.
ok("intro style none: 0 s", ctx.introSeconds({ intro_style: "none", intro_seconds: 2.4 }) === 0);
ok("intro style kindle: its seconds", ctx.introSeconds({ intro_style: "kindle", intro_seconds: 2.4 }) === 2.4);
ok("intro: missing is 2.4 s", ctx.introSeconds({}) === 2.4);
ok("advance: 1/15 s at speed 1", Math.abs(ctx.advance(0, 1 / 15, 1, 48, false, 15) - 1 / 15) < 1e-9);
ok("advance: wraps at the period once the intro is over", ctx.advance(47.99, 0.05, 1, 48, true, 15) < 0.1);
ok("advance: a suspend moves at most two frames", ctx.advance(10, 3600, 1, 48, true, 15) <= 10 + 2 / 15 + 1e-9);
ok("advance: speed doubles the step", Math.abs(ctx.advance(0, 0.1, 2, 48, true, 15) - 0.2) < 1e-9);
ok("still file", ctx.stillFile("/h/.cache/simurvan/still", "lapis", 1920, 1080) === "/h/.cache/simurvan/still/lapis-1920x1080.png");
// ADR 0363: the cost. The intro (fast: Chini's ink draws out at about
// 560 px a second) is paced at 15 fps at least; the loop at its own.
ok("pace: the intro at 15 fps at least (a theme of one's own at 4)", typeof ctx.paceFps === "function" && ctx.paceFps(4, false, false) === 15);
ok("pace: the loop at the theme's own fps", typeof ctx.paceFps === "function" && ctx.paceFps(4, true, false) === 4);
ok("pace: a faster theme keeps its fps in the intro", typeof ctx.paceFps === "function" && ctx.paceFps(30, false, false) === 30);
ok("pace: on battery the intro keeps the battery fps", typeof ctx.paceFps === "function" && ctx.paceFps(5, false, true) === 5);
ok("pace: nothing is 15", typeof ctx.paceFps === "function" && ctx.paceFps(undefined, true, false) === 15);
// One tiled window on a 1920x1080 screen under a 40 px bar, 14 px gaps:
// only the bar's strip and the gaps show (92 %), so it freezes.
// Saman's measurement on main (2026-12-28 22:5x): moving within noise of
// still, so freezing the bar's strip and the gaps (a visible change) is not
// worth it: covered stays at 97 % as ADR 0355 had it.
ok("covered at 97 %, as before", ctx.COVERED_AT === 0.97);
ok("coverage: one tiled window under the bar does not freeze it", !ctx.covered(false, [{ x: 14, y: 54, w: 1892, h: 1012 }], 1920, 1080));
ok("coverage: a window over the whole screen does", ctx.covered(false, [{ x: 0, y: 0, w: 1920, h: 1080 }], 1920, 1080));
ok("coverage: two thirds do not", !ctx.covered(false, [{ x: 0, y: 0, w: 1280, h: 1080 }], 1920, 1080));
// A layer at the screen's own size only adds a pass.
ok("layer only below full size", typeof ctx.useLayer === "function" && ctx.useLayer(0.75) && ctx.useLayer(0.5) && !ctx.useLayer(1));
ok("the still is grabbed at most 5 times", ctx.STILL_TRIES === 5);
// CodeRabbit on #421: windows on top of each other (grouped tabs share one
// rectangle) are counted once: the union, not the sum.
ok("coverage: two tabs on one 45 % rectangle are 45 %", Math.abs(ctx.coverage([{ x: 0, y: 0, w: 960, h: 972 }, { x: 0, y: 0, w: 960, h: 972 }], 1920, 1080) - 0.45) < 1e-9);
ok("coverage: two tabs on one rectangle do not cover", !ctx.covered(false, [{ x: 0, y: 0, w: 1440, h: 1080 }, { x: 0, y: 0, w: 1440, h: 1080 }], 1920, 1080));
ok("coverage: a partial overlap is counted once", Math.abs(ctx.coverage([{ x: 0, y: 0, w: 100, h: 100 }, { x: 50, y: 50, w: 100, h: 100 }], 200, 200) - 17500 / 40000) < 1e-9);
EOF
)

# ---- 2. Built-in manifests and shaders --------------------------------
SHADERS=$ROOT/shell/shaders
for pair in lapis:lajvard-night:15 porcelain:chini-tiles:15 night:abrisham-silk:15; do
    t=${pair%%:*} rest=${pair#*:}
    s=${rest%%:*} fps=${rest#*:}
    # ADR 0400: a built-in theme's look is in its own theme.toml, as one's own.
    j=$ROOT/themes/$t/theme.toml
    check "themes/$t/theme.toml is TOML" python3 -c 'import sys, tomllib; tomllib.load(open(sys.argv[1], "rb"))' "$j"
    check "themes/$t wears $s, its loop at $fps fps" python3 -c 'import sys, tomllib; m = tomllib.load(open(sys.argv[1], "rb")); b = m["background"]; sys.exit(0 if m["name"] == sys.argv[2] and b["kind"] == "shader" and b["shader"] == sys.argv[3] and b["intro"]["seconds"] == 2.4 and m["motion"]["fps"] == int(sys.argv[4]) else 1)' "$j" "$t" "$s" "$fps"
    check "the $s shader's source is there" test -s "$SHADERS/$s.frag"
    check "  ... and is GLSL 440 for qsb" grep -q '^#version 440' "$SHADERS/$s.frag"
    check "  ... reads the shell's uniforms" grep -q 'uniform buf' "$SHADERS/$s.frag"
    check "  ... the theme.toml is embedded" grep -qF "themes/$t/theme.toml" "$ROOT/crates/simurvan-theme/src/lib.rs"
    check "  ... the Rust allow-list has $s" grep -qF "id: \"$s\"" "$ROOT/crates/simurvan-theme/src/manifest.rs"
done
check "porcelain draws Chini at 3/4" python3 -c 'import sys, tomllib; sys.exit(0 if tomllib.load(open(sys.argv[1], "rb"))["motion"]["scale"] == 0.75 else 1)' "$ROOT/themes/porcelain/theme.toml"
nfrag=$(find "$SHADERS" -name '*.frag' | wc -l)
check "one .frag per shader id, none else (got $nfrag)" test "$nfrag" -eq 3
QSB=$(command -v qsb || command -v qsb6 || true)
[[ -n $QSB || ! -x /usr/lib/qt6/bin/qsb ]] || QSB=/usr/lib/qt6/bin/qsb
if [[ -n $QSB ]]; then
    tmp=$(mktemp -d)
    for f in "$SHADERS"/*.frag; do
        check "qsb builds ${f##*/}" "$QSB" --glsl "100es,120,150" --hlsl 50 --msl 12 -o "$tmp/${f##*/}.qsb" "$f"
    done
    rm -rf -- "$tmp"
else
    echo "SKIP qsb not here: the shaders are built by the package (qt6-shadertools)"
fi
check "no .qsb committed (built at package time)" test -z "$(cd "$ROOT" && git ls-files 'shell/shaders/*.qsb')"

# ---- 3. Films through the binary --------------------------------------
BIN=${SIMURVAN_BIN:-$ROOT/target/debug/simurvan}
if [[ -x $BIN ]]; then
    home=$(mktemp -d)
    own=$home/.config/simurvan/themes
    mk() { # mk NAME BACKGROUND_JSON
        mkdir -p "$own/$1"
        node -e 'const fs=require("fs"); const m=JSON.parse(fs.readFileSync(process.argv[1],"utf8")); m.name=process.argv[2]; m.display_name="Mine"; m.background=JSON.parse(process.argv[3]); fs.writeFileSync(process.argv[4], JSON.stringify(m));' \
            "$ROOT/crates/simurvan-theme/tests/fixtures/night.theme.json" "$1" "$2" "$own/$1/theme.json"
    }
    render() { HOME=$home XDG_CONFIG_HOME=$home/.config SIMURVAN_SHARE_THEMES=$home/none "$BIN" theme render quickshell --theme "$1" 2>/dev/null; }
    field() { node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const v=JSON.parse(s); console.log(eval("v."+process.argv[1]));})' "$1"; }
    mk films '{"kind":"shader","shader":"abrisham-silk"}'
    check "own shader theme renders a shader" test "$(render films | field background.kind)" = shader
    : >"$own/films/intro.mp4"
    : >"$own/films/loop.webm"
    check "intro.mp4 + loop.webm are found: video" test "$(render films | field background.kind)" = video
    check "  ... the intro's full path" test "$(render films | field background.films.intro)" = "$own/films/intro.mp4"
    check "  ... the loop's full path" test "$(render films | field background.films.loop)" = "$own/films/loop.webm"
    mk stems '{"kind":"still","path":"wallpapers/1-forest.jpg"}'
    mkdir -p "$own/stems/wallpapers" "$own/stems/backgrounds/loops"
    : >"$own/stems/wallpapers/1-forest.jpg"
    : >"$own/stems/backgrounds/loops/forest.mkv"
    check "backgrounds/loops/<stem>.mkv is matched to its picture" \
        test "$(render stems | field 'background.films_by_stem.forest.loop')" = "$own/stems/backgrounds/loops/forest.mkv"
    check "the plan names the theme's own picture (ADR 0414)" \
        test "$(render stems | field 'background.picture')" = "$own/stems/wallpapers/1-forest.jpg"
    mk named '{"kind":"video","loop":"films/sea.mp4"}'
    mkdir -p "$own/named/films"
    : >"$own/named/films/sea.mp4"
    : >"$own/named/loop.mp4"
    check "a film named in theme.json wins" test "$(render named | field background.films.loop)" = "$own/named/films/sea.mp4"
    check "the built-in lapis renders lajvard-night" test "$(render lapis | field background.shader)" = lajvard-night
    check "  ... with its motion numbers" test "$(render lapis | field motion.battery_fps)" = 5
    rm -rf -- "$home"
else
    echo "SKIP no simurvan binary: films through the binary (set SIMURVAN_BIN)"
fi

# ---- 4. The wiring, as text --------------------------------------------
MW=$ROOT/shell/bar/MovingWallpaper.qml
WP=$ROOT/shell/bar/Wallpaper.qml
MQ=$ROOT/shell/services/Motion.qml
FILM=$ROOT/shell/bar/MovingFilm.qml
check "the wallpaper holds the moving layer" grep -q 'MovingWallpaper {' "$WP"
check "  ... over the picture, which stays as the still" grep -q 'WallpaperPicture {' "$WP"
check "  ... told the theme's picture for an older theme file (Greptile on #508)" grep -q 'Logic.kind(root.bg, root.picture, Theme.wallpaper)' "$MW"
check "frames are paced by a Timer" grep -q 'id: pacing' "$MW"
check "  ... at the decision's fps" grep -q 'interval: Math.round(1000 / Logic.paceFps(root.decision.fps' "$MW"
check "  ... and only while moving and seen" grep -q 'running: root.visible && root.moving' "$MW"
check "no NumberAnimation drives the time" bash -c '! grep -qE "NumberAnimation[^}]*(time|intro)" "$1" && ! grep -q "on time" "$1"' _ "$MW"
check "drawn into a smaller layer (textureSize)" grep -q 'layer.textureSize: Qt.size(Math.max(1, Math.round(root.width \* root.drawScale))' "$MW"
check "the precompiled .qsb is loaded" grep -q 'fragmentShader: Qt.resolvedUrl("../shaders/" + root.bg.shader + ".frag.qsb")' "$MW"
check "a shader that fails leaves the still" grep -q 'ShaderEffect.Error' "$MW"
check "  ... shown only once compiled" grep -q 'item.status === ShaderEffect.Compiled' "$MW"
check "the intro uniform" grep -q 'intro: Logic.introAt(root.introElapsed, root.introSeconds)' "$MW"
check "the intro on a theme switch" grep -q 'onThemeNameChanged: restart()' "$MW"
check "still: the frame at still_at" grep -q 'root.time = root.stillAt' "$MW"
check "the still cache path" grep -q '/simurvan/still"' "$MW"
check "  ... named <theme>-<W>x<H>.png" grep -q 'Logic.stillFile(root.stillDir, root.themeName, root.width, root.height)' "$MW"
check "QtMultimedia only through a Loader" bash -c '! grep -q "import QtMultimedia" "$1" && grep -q "source: active ? \"MovingFilm.qml\"" "$1"' _ "$MW"
# Greptile on #415: a new film clears an earlier failure and keeps a pause.
check "a new film clears the failure" grep -q 'function reset()' "$FILM"
check "  ... called when intro or loop change" bash -c 'grep -q "onIntroChanged: root.reset()" "$1" && grep -q "onLoopChanged: root.reset()" "$1"' _ "$FILM"
# ADR 0398, fast paths: shown from its first decoded frame, never from "playing" (a
# black flash over the still); the frame watch is off once it is there.
check "a film is shown from its first frame" bash -c 'grep -q "target: out.videoSink" "$1" && grep -q "enabled: !root.started" "$1" && grep -q "function onVideoFrameChanged()" "$1" && ! grep -q "PlayingState" "$1"' _ "$FILM"
check "  ... and plays only when not paused" grep -q 'if (!root.paused)' "$FILM"
# Greptile on #415: the still is drawn by its own shader, never by moving
# the live one, and the cache is tried again until it is saved.
check "the still is grabbed from its own shader" grep -q 'id: stillShot' "$MW"
check "  ... the live time is never moved for it" bash -c '! grep -q "keepTime" "$1"' _ "$MW"
check "  ... the cache timer repeats until saved" grep -q 'repeat: true // until saved' "$MW"
check "intro seconds follow the style" grep -q 'Logic.introSeconds(root.bg)' "$MW"
check "a film is muted (no audio output)" grep -q 'audioOutput: null' "$FILM"
check "  ... loops after its intro" grep -q 'MediaPlayer.Infinite' "$FILM"
check "  ... pauses when frozen" grep -q 'item.paused = Qt.binding(() => root.decision.mode !== "moving")' "$MW"
check "  ... and fails to the still" grep -q 'root.failed = true' "$FILM"
# CodeRabbit on #421: an intro-only film that has ended is no longer
# playing, so it stops covering the picture (which then shows again), its
# report stops ticking, and a resume does not play the intro again.
check "  ... its end is decided by MotionLogic.filmEnd" grep -q 'Logic.filmEnd(root.inIntro, root.loop)' "$FILM"
check "  ... an ended film is not playing (the picture shows again)" grep -q 'readonly property bool playing: !failed && started && !ended' "$FILM"
check "  ... a new film is not ended" bash -c 'awk "/function reset/,/^    }/" "$1" | grep -q "root.ended = false"' _ "$FILM"
check "  ... a resume does not play an ended intro again" grep -q 'onPausedChanged: if (!root.ended)' "$FILM"
check "films use the film decision (still on battery)" grep -q 'Motion.filmDecision(root.screen)' "$MW"
check "Motion decides through MotionLogic.decide" grep -q 'Logic.decide(root.prefs, root.input(screen))' "$MQ"
check "  ... power saver from Status" grep -q 'Status.powerProfile === "power-saver"' "$MQ"
check "  ... idle from the compositor" grep -q 'IdleMonitor' "$MQ"
check "  ... fullscreen per screen" grep -q 'ws.hasFullscreen' "$MQ"
check "  ... reduce motion" grep -q 'reduced_motion: Theme.reducedMotion' "$MQ"
check "  ... the settings: Motion and Reduce on battery" bash -c 'grep -q "root.settings.motion === \"still\"" "$1" && grep -q "reduce_on_battery !== false" "$1"' _ "$MQ"
check "  ... starts no program" bash -c '! grep -q "Process" "$1"' _ "$MQ"
check "the wallpaper section is a layer" grep -q 'Section { id: wallpaperSection; name: "wallpaper" }' "$ROOT/shell/services/Layers.qml"
check "  ... its system defaults: moving, reduce on battery" node -e 'const m=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); process.exit(m.motion==="moving"&&m.reduce_on_battery===true?0:1)' "$ROOT/shell/settings/wallpaper.json"
check "the Rust decision says it shares the table" grep -q 'motion_decide.json' "$ROOT/crates/simurvan-theme/tests/motion_background.rs"

# ---- 5. Packaging -------------------------------------------------------
STAGE=$ROOT/packaging/stage.sh
check "stage installs each theme's folder whole" grep -qF 'install -Dm644 -- "$d$f" "$share/themes/$t/$f"' "$STAGE"
check "stage renders from its own copies" grep -qF 'export SIMURVAN_SHARE_THEMES=$share/themes' "$STAGE"
check "stage builds every .frag to .qsb" grep -qF '"$qsb" --glsl "100es,120,150" --hlsl 50 --msl 12 -o "$f.qsb" "$f"' "$STAGE"
check "the package requires qsb" grep -qF 'SIMURVAN_REQUIRE_QSB=1 "$(_src)/packaging/stage.sh"' "$ROOT/packaging/simurvan/PKGBUILD"
check "  ... installed for the build (makepkg runs --nodeps)" grep -qF 'pacman --config "$PACMAN_CONF" -S --needed --noconfirm qt6-shadertools' "$ROOT/packaging/build-packages.sh"
check "  ... and makes with qt6-shadertools" grep -q 'makedepends=(.*qt6-shadertools' "$ROOT/packaging/simurvan/PKGBUILD"
check "QtMultimedia in the base set" grep -qF '"qt6-multimedia",' "$ROOT/crates/simurvan-system/src/baseline.rs"
check "  ... with its FFmpeg backend" grep -qF '"qt6-multimedia-ffmpeg",' "$ROOT/crates/simurvan-system/src/baseline.rs"
if [[ -x $BIN ]]; then
    dest=$(mktemp -d)
    if bash "$STAGE" "$dest" "$BIN" >/dev/null 2>&1; then
        for t in night porcelain lapis; do
            check "staged /usr/share/simurvan/themes/$t/theme.toml" test -s "$dest/usr/share/simurvan/themes/$t/theme.toml"
        done
        # ADR 0400: each folder whole, as in the repository; the old picture
        # paths link into them for one release.
        check "staged sunset's folder whole" cmp -s "$ROOT/themes/sunset/wallpapers/1-sunset.jpg" "$dest/usr/share/simurvan/themes/sunset/wallpapers/1-sunset.jpg"
        check "  ... its old picture path links into it" test "$(readlink "$dest/usr/share/simurvan/wallpapers/sunset.jpg")" = "../themes/sunset/wallpapers/1-sunset.jpg"
        check "  ... nothing staged in a theme's folder runs" test -z "$(find "$dest/usr/share/simurvan/themes" -mindepth 2 -type f -perm /111)"
        check "staged the shaders' sources" test -s "$dest/usr/share/simurvan/shell/shaders/chini-tiles.frag"
        if [[ -n $QSB ]]; then
            check "staged the .qsb" test -s "$dest/usr/share/simurvan/shell/shaders/chini-tiles.frag.qsb"
        fi
        check "the staged lapis.json carries its shader" grep -q '"shader":"lajvard-night"' "$dest/usr/share/simurvan/themes/lapis.json"
    else
        FAIL=$((FAIL + 1))
        echo "FAIL packaging/stage.sh did not stage"
    fi
    rm -rf -- "$dest"
fi

# ---- 6. The cost (ADR 0363) ----------------------------------------------
check "the Timer paces the intro and the loop apart" grep -q 'interval: Math.round(1000 / Logic.paceFps(root.decision.fps, root.introDone, Motion.slowed))' "$MW"
check "Motion says when the battery rules slow it" grep -q 'readonly property bool slowed: root.onBattery && root.reduceOnBattery' "$MQ"
check "the layer only below the screen's size" grep -q 'layer.enabled: root.kind === "shader" && shaderLoader.ready && Logic.useLayer(root.drawScale)' "$MW"
check "the moving layer says when it covers the picture" grep -q 'readonly property bool covering: root.drawn && root.opacity === 1' "$MW"
check "  ... and the picture is not drawn under it" grep -q 'visible: !moving.covering' "$WP"
check "the still's grab is tried a bounded number of times" grep -q 'root.grabTries < Logic.STILL_TRIES' "$MW"
# CodeRabbit on #421: the shot stays loaded through the fifth try's grab.
check "  ... the shot stays loaded while a grab runs" grep -q '(root.grabbing || root.grabTries < Logic.STILL_TRIES)' "$MW"
check "  ... grabbing is set before the try is counted" bash -c 'awk "/function grabStill/,/^    }/" "$1" | grep -n -e "root.grabbing = true" -e "root.grabTries += 1" | head -1 | grep -q grabbing' _ "$MW"
# A tool for measuring, not part of the installed system (ADR 0324 lists
# only what the system runs): tools/, run from a checkout or a raw URL.
BENCH=$ROOT/tools/motion-bench.sh
check "the bench script is there and runs" test -x "$BENCH"
check "  ... and tests/lint_test.sh shellchecks tools/" grep -q 'shellcheck -x -P SCRIPTDIR tools/\*.sh' "$ROOT/tests/lint_test.sh"
check "  ... and it is not shipped as a system program" test ! -e "$ROOT/system/usr/share/simurvan/bin/motion-bench"
if command -v shellcheck >/dev/null; then
    check "  ... shellcheck clean" shellcheck -x -P SCRIPTDIR "$BENCH"
else
    echo "SKIP shellcheck not here (the Shell job runs it)"
fi
bh=$(mktemp -d)
# Greptile on #421: the bench's checks must not read the screens of the
# machine they run on. A stand-in hyprctl that shows only a screen no
# fake report names (DP-9) is first on PATH for every check below, as on
# a developer's machine; the checks name their screens themselves
# (MOTION_BENCH_SCREENS), and the two that test reading hyprctl unset it.
mkdir -p "$bh/fakebin"
printf 'DP-9\n' >"$bh/hypr-screens"
cat >"$bh/fakebin/hyprctl" <<'HYPR'
#!/bin/sh
[ "$1 $2" = "monitors -j" ] || exit 1
sep=""
printf '['
for n in $(cat "$HYPR_SCREENS"); do printf '%s{"id": 0, "name": "%s"}' "$sep" "$n"; sep=", "; done
printf ']\n'
HYPR
chmod 0755 "$bh/fakebin/hyprctl"
export PATH="$bh/fakebin:$PATH" HYPR_SCREENS="$bh/hypr-screens"
export MOTION_BENCH_SCREENS="eDP-1 HDMI-A-1"
mkdir -p "$bh/cfg/simurvan"
printf '{"motion":"moving","reduce_on_battery":false}\n' >"$bh/cfg/simurvan/wallpaper.json"
# The bench refuses root (Greptile on #421), and CI's Arch job runs as
# root: there its runs are made as nobody, over files nobody owns.
AS=()
if ((EUID == 0)); then
    check "  ... refuses to run as root" bash -c '! "$1" --dry-run >/dev/null 2>&1' _ "$BENCH"
    AS=(setpriv --reuid=65534 --regid=65534 --clear-groups --)
    chmod 0755 "$bh"
fi
own() { ((EUID == 0)) && chown -R 65534:65534 "$bh"; return 0; }
own
check "  ... --dry-run says its plan" "${AS[@]}" bash -c 'XDG_CONFIG_HOME=$1/cfg "$2" --dry-run | grep -q "moving 30 s, then still 30 s"' _ "$bh" "$BENCH"
check "  ... --dry-run leaves the settings as they were" "${AS[@]}" bash -c 'XDG_CONFIG_HOME=$1/cfg "$2" --dry-run >/dev/null; grep -qx "{\"motion\":\"moving\",\"reduce_on_battery\":false}" "$1/cfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
check "  ... busy from the GPU's idle time" bash -c 'source "$1"; test "$(busy_from_idle 30000 3000)" = 90.0' _ "$BENCH"
check "  ... busy never below 0" bash -c 'source "$1"; test "$(busy_from_idle 1000 1200)" = 0.0' _ "$BENCH"
check "  ... watts from microjoules" bash -c 'source "$1"; test "$(watts_from_uj 30000000 30000)" = 1.00' _ "$BENCH"
check "  ... a counter that wrapped" bash -c 'source "$1"; test "$(watts_from_uj -1000000 1000 2000000)" = 1.00' _ "$BENCH"
check "  ... CPU share from clock ticks" bash -c 'source "$1"; test "$(cpu_share 300 30000 100)" = 10.0' _ "$BENCH"
check "  ... the settings restored after a run (fake sysfs, 1 s)" "${AS[@]}" bash -c '
    XDG_CONFIG_HOME=$1/cfg MOTION_STATE=$1/none MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >"$1/out" 2>&1
    grep -qx "{\"motion\":\"moving\",\"reduce_on_battery\":false}" "$1/cfg/simurvan/wallpaper.json" && grep -q "moving" "$1/out" && grep -q "still" "$1/out"' _ "$bh" "$BENCH"
# Greptile on #421: NVIDIA is asked only about its display device, by its
# address, and only when that device is awake (its HDMI sound being awake
# says nothing about the GPU).
nv=$bh/nvsys/bus/pci/devices
mkdir -p "$nv/0000:01:00.0/power" "$nv/0000:01:00.1/power"
printf '0x10de\n' | tee "$nv/0000:01:00.0/vendor" >"$nv/0000:01:00.1/vendor"
printf '0x030000\n' >"$nv/0000:01:00.0/class"
printf '0x040300\n' >"$nv/0000:01:00.1/class"
printf 'suspended\n' >"$nv/0000:01:00.0/power/runtime_status"
printf 'active\n' >"$nv/0000:01:00.1/power/runtime_status"
check "  ... NVIDIA asleep with its sound awake: not asked" bash -c 'MOTION_BENCH_SYS=$1/nvsys; source "$2"; declare -F nvidia_gpu_awake >/dev/null && test -z "$(nvidia_gpu_awake)"' _ "$bh" "$BENCH"
check "  ... NVIDIA awake: asked by its address" bash -c 'printf "active\n" >"$1/nvsys/bus/pci/devices/0000:01:00.0/power/runtime_status"; MOTION_BENCH_SYS=$1/nvsys; source "$2"; test "$(nvidia_gpu_awake)" = 0000:01:00.0' _ "$bh" "$BENCH"
check "  ... nvidia-smi is given that address" grep -q 'nvidia-smi --id="$nvid"' "$BENCH"
# Greptile on #421: the settings are only ever written as the person, never
# through a link, and never without a backup made first.
check "  ... never runs as root (only --watts reads RAPL through sudo)" bash -c 'grep -q "if ((EUID == 0)); then" "$1" && grep -q "sudo -n cat -- \"\$1\"" "$1" && ! grep -q "sudo -E" "$1"' _ "$BENCH"
printf 'mine\n' >"$bh/target.json"
mkdir -p "$bh/lcfg/simurvan"
ln -s "$bh/target.json" "$bh/lcfg/simurvan/wallpaper.json"
own
check "  ... a settings file that is a link is refused, its target untouched" "${AS[@]}" bash -c '
    ! XDG_CONFIG_HOME=$1/lcfg MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >/dev/null 2>&1 && test "$(cat "$1/target.json")" = mine' _ "$bh" "$BENCH"
check "  ... no backup, no run: the settings untouched" "${AS[@]}" bash -c '
    ! TMPDIR=$1/none XDG_CONFIG_HOME=$1/cfg MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >/dev/null 2>&1 &&
    grep -qx "{\"motion\":\"moving\",\"reduce_on_battery\":false}" "$1/cfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
# CodeRabbit on #421: a settings file that cannot be written stops the run
# (non-zero, no rows); one changed by someone else during the run is left
# as it is, and the backup's path is said.
mkdir -p "$bh/rcfg/simurvan"
printf '{"motion":"moving"}\n' >"$bh/rcfg/simurvan/wallpaper.json"
own
chmod 0444 "$bh/rcfg/simurvan/wallpaper.json"
check "  ... a settings file it cannot write stops it, non-zero" "${AS[@]}" bash -c '
    ! XDG_CONFIG_HOME=$1/rcfg MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >"$1/rout" 2>&1 && ! grep -q "^moving " "$1/rout"' _ "$bh" "$BENCH"
mkdir -p "$bh/ccfg/simurvan"
printf '{"motion":"moving"}\n' >"$bh/ccfg/simurvan/wallpaper.json"
own
check "  ... a change made during the run is kept, the backup named" "${AS[@]}" bash -c '
    c=$1/ccfg/simurvan/wallpaper.json
    ( sleep 1; printf "{\"motion\":\"still\",\"mine\":1}\n" >"$c" ) &
    ! XDG_CONFIG_HOME=$1/ccfg MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=2 MOTION_BENCH_SETTLE=0 "$2" >"$1/cout" 2>&1
    r=$?; wait
    ((r == 0)) && grep -q "\"mine\":1" "$c" && grep -q "backup kept at" "$1/cout"' _ "$bh" "$BENCH"
# Greptile on #421: a write that emptied the file and then failed (a full
# disk) is the bench's own doing: the file is put back from the backup.
mkdir -p "$bh/fcfg/simurvan"
printf '{"motion":"still","mine":2}\n' >"$bh/fcfg/simurvan/wallpaper.json"
check "  ... a write that truncated and failed is put back from the backup" bash -c '
    export XDG_CONFIG_HOME=$1/fcfg TMPDIR=$1
    source "$2"
    declare -F write_settings >/dev/null || exit 1
    write_settings() { : >"$CONF"; return 1; }
    save_settings || exit 1
    b=$BACKUP
    set_motion moving 2>/dev/null && exit 1
    restore_settings 2>/dev/null
    grep -qx "{\"motion\":\"still\",\"mine\":2}" "$CONF" && test ! -e "$b"' _ "$bh" "$BENCH"
check "  ... a write that failed before touching the file leaves it, backup gone" bash -c '
    export XDG_CONFIG_HOME=$1/fcfg TMPDIR=$1
    source "$2"
    write_settings() { return 1; }
    save_settings || exit 1
    b=$BACKUP
    set_motion moving 2>/dev/null && exit 1
    restore_settings 2>/dev/null
    grep -qx "{\"motion\":\"still\",\"mine\":2}" "$CONF" && test ! -e "$b"' _ "$bh" "$BENCH"
# Saman 2026-12-28 22:56: the bench must know it measured what it says. The
# shell reports each screen's wallpaper ($XDG_RUNTIME_DIR/simurvan/motion/
# <screen>.json); the bench reads it after each switch and at each half's
# end, stops when a half is not what it set, and says so loudly when the
# shell reports nothing (older than ADR 0363).
check "the wallpaper reports its state per screen" grep -q '"/simurvan/motion/"' "$MW"
check "  ... ticking is the Timer's own running" grep -q 'ticking: root.kind === "shader" ? pacing.running' "$MW"
check "  ... with why: covered, battery, power saver, reduced motion, idle or locked, the setting" bash -c 'for k in covered on_battery power_saver reduced_motion locked_or_idle chosen layer drawn kind mode fps; do grep -q "$k: " "$1" || exit 1; done' _ "$MW"
check "  ... written only when it changes (no clock)" grep -q 'onReportChanged: root.writeReport()' "$MW"
sd=$bh/state
mkdir -p "$sd"
st() { printf '%s\n' "$2" >"$sd/$1.json"; }
verdict() { bash -c 'source "$1"; MOTION_STATE=$2 motion_verdict "$3" 0' _ "$BENCH" "$sd" "$1"; }
export BENCH sd
export -f verdict
mv_ok='{"screen":"eDP-1","kind":"shader","mode":"moving","fps":15,"ticking":true,"layer":true,"drawn":true,"chosen":"moving","covered":false,"on_battery":false,"power_saver":false,"reduced_motion":false,"locked_or_idle":false}'
still_ok='{"screen":"eDP-1","kind":"shader","mode":"still","fps":15,"ticking":false,"layer":true,"drawn":true,"chosen":"still","covered":false,"on_battery":false,"power_saver":false,"reduced_motion":false,"locked_or_idle":false}'
check "  ... no report: unverified, said" bash -c 'source "$1"; v=$(MOTION_STATE=$2/none motion_verdict moving 0); test "${v%% *}" = unverified' _ "$BENCH" "$bh"
st eDP-1 "$mv_ok"
check "  ... moving and ticking: ok" bash -c 'test "$(verdict moving | cut -d" " -f1)" = ok' 
check "  ... the same report is not still" bash -c 'test "$(verdict still | cut -d" " -f1)" = wrong'
st eDP-1 "${mv_ok/\"covered\":false/\"covered\":true}"
st eDP-1 "$(sed 's/"mode":"moving"/"mode":"frozen"/; s/"ticking":true/"ticking":false/' <<<"${mv_ok/\"covered\":false/\"covered\":true}")"
check "  ... frozen by windows: wrong, and says covered" bash -c 'v=$(verdict moving); test "${v%% *}" = wrong && grep -q covered <<<"$v"'
st eDP-1 "$(sed 's/"mode":"moving"/"mode":"still"/; s/"ticking":true/"ticking":false/; s/"power_saver":false/"power_saver":true/' <<<"$mv_ok")"
check "  ... still by the power saver: wrong, and says power saver" bash -c 'v=$(verdict moving); test "${v%% *}" = wrong && grep -q "power saver" <<<"$v"'
st eDP-1 "$(sed 's/"kind":"shader"/"kind":"still"/; s/"mode":"moving"/"mode":"moving"/; s/"ticking":true/"ticking":false/; s/"drawn":true/"drawn":false/' <<<"$mv_ok")"
check "  ... a theme that does not move: wrong, and says so" bash -c 'v=$(verdict moving); test "${v%% *}" = wrong && grep -q "does not move" <<<"$v"'
st eDP-1 "$still_ok"
check "  ... still and not ticking (its one screen shown): ok" bash -c 'test "$(MOTION_BENCH_SCREENS=eDP-1 verdict still | cut -d" " -f1)" = ok'
st eDP-1 "${still_ok/\"ticking\":false/\"ticking\":true}"
check "  ... still but the Timer still runs: wrong" bash -c 'test "$(verdict still | cut -d" " -f1)" = wrong'
st eDP-1 "$mv_ok"
st HDMI-A-1 "$(sed 's/eDP-1/HDMI-A-1/; s/"mode":"moving"/"mode":"frozen"/; s/"ticking":true/"ticking":false/; s/"covered":false/"covered":true/' <<<"$mv_ok")"
check "  ... one screen moving, another frozen: ok, the other named" bash -c 'v=$(verdict moving); test "${v%% *}" = ok && grep -q HDMI-A-1 <<<"$v"'
rm -f "$sd/HDMI-A-1.json"
touch -d '2000-01-01' "$sd/eDP-1.json"
check "  ... a report older than the running shell is not read" bash -c 'source "$1"; v=$(MOTION_STATE=$2 motion_verdict moving 1000000000); test "${v%% *}" = unverified' _ "$BENCH" "$sd"
# Greptile on #421: a screen that is gone does not count. The shell marks
# its report gone when the screen's wallpaper goes, and the bench reads
# only screens Hyprland still shows (MOTION_BENCH_SCREENS in tests).
check "  ... a screen's wallpaper marks its report gone when it goes" grep -q 'Component.onDestruction: root.writeGone()' "$MW"
check "  ... and that write is not left to an event loop that ends" grep -q 'blockWrites: true' "$MW"
st eDP-1 "$still_ok"
st HDMI-A-1 "${mv_ok//eDP-1/HDMI-A-1}"
check "  ... a report from an unplugged screen is not read (still: ok)" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS=eDP-1 MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = ok' _ "$BENCH" "$sd"
check "  ... but it is while Hyprland shows that screen" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS="eDP-1 HDMI-A-1" MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = wrong' _ "$BENCH" "$sd"
st HDMI-A-1 '{"screen":"HDMI-A-1","mode":"gone","ticking":false}'
# (No screens named here, so every report is read: only the gone mark
# keeps it out.)
check "  ... a report marked gone is not read" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS= MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = ok && ! grep -q HDMI <<<"$v"' _ "$BENCH" "$sd"
rm -f "$sd/HDMI-A-1.json"
check "  ... the screens from hyprctl monitors -j" bash -c 'source "$1"; unset MOTION_BENCH_SCREENS; hyprctl() { printf "[{\"id\": 0, \"name\": \"eDP-1\", \"description\": \"x\"}, {\"id\": 1, \"name\": \"DP-2\"}]\n"; }; test "$(screens_now | tr "\n" " ")" = "eDP-1 DP-2 "' _ "$BENCH"
# Graphite on #421: hyprctl monitors -j nests the active and special
# workspace in each monitor, each with its own "name" ("1", ""), and a
# description may hold braces or the word name; only a monitor's own name
# is a screen, so switching workspaces does not change the screens.
hypr_real() { # hypr_real WORKSPACE -> monitors as Hyprland prints them
    printf '[{\n    "id": 0,\n    "name": "eDP-1",\n    "description": "Panel {\\"name\\": x} name",\n    "make": "BOE",\n    "width": 1920,\n    "activeWorkspace": {\n        "id": %s,\n        "name": "%s"\n    },\n    "specialWorkspace": {\n        "id": 0,\n        "name": ""\n    },\n    "reserved": [0, 30, 0, 0],\n    "availableModes": ["1920x1080@60.00Hz"]\n},{\n    "id": 1,\n    "name": "DP-2",\n    "description": "name",\n    "make": "name",\n    "activeWorkspace": {\n        "id": 4,\n        "name": "web"\n    },\n    "specialWorkspace": {\n        "id": -98,\n        "name": "special:scratch"\n    }\n}]\n' "$1" "$1"
}
export -f hypr_real
check "  ... only each monitor's own name, not its workspaces' or its description's" bash -c 'source "$1"; unset MOTION_BENCH_SCREENS; hyprctl() { hypr_real 1; }; test "$(screens_now | tr "\n" " ")" = "eDP-1 DP-2 "' _ "$BENCH"
check "  ... so a workspace switch does not change the screens" bash -c 'source "$1"; unset MOTION_BENCH_SCREENS; hyprctl() { hypr_real 1; }; a=$(screens_key); hyprctl() { hypr_real 3; }; test "$a" = "$(screens_key)"' _ "$BENCH"
# CodeRabbit on #421: still is verified only when every screen Hyprland
# shows sent a usable report; a shown screen with none (or one marked
# gone) leaves still UNVERIFIED, named. Moving needs one screen ticking,
# and names the screens it has no word from.
st eDP-1 "$still_ok"
check "  ... still with a shown screen that sent no report: unverified, named" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS="eDP-1 HDMI-A-1" MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = unverified && grep -q HDMI-A-1 <<<"$v"' _ "$BENCH" "$sd"
st HDMI-A-1 '{"screen":"HDMI-A-1","mode":"gone","ticking":false}'
check "  ... nor with one whose report is marked gone while it is shown" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS="eDP-1 HDMI-A-1" MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = unverified && grep -q HDMI-A-1 <<<"$v"' _ "$BENCH" "$sd"
rm -f "$sd/HDMI-A-1.json"
check "  ... still with a report from every shown screen: ok" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS=eDP-1 MOTION_STATE=$2 motion_verdict still 0); test "${v%% *}" = ok' _ "$BENCH" "$sd"
st eDP-1 "$mv_ok"
check "  ... moving on one screen with no word from another: ok, the other named" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS="eDP-1 HDMI-A-1" MOTION_STATE=$2 motion_verdict moving 0); test "${v%% *}" = ok && grep -q "no report from HDMI-A-1" <<<"$v"' _ "$BENCH" "$sd"
# Greptile on #421: a pause and a restart within one half (a fullscreen
# window opened and closed) rewrites the report, so a report written
# after the half's start marks its row INVALID.
st eDP-1 "$mv_ok"
check "  ... a report rewritten during the half is named" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); touch -d "2001-01-01" "$2/eDP-1.json"; test "$(MOTION_STATE=$2 changed_since "$s0")" = eDP-1' _ "$BENCH" "$sd"
check "  ... one written before it is not" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); test -z "$(MOTION_STATE=$2 changed_since "$s0")"' _ "$BENCH" "$sd"
# ADR 0386: a report whose time is ahead of the clock (a clock stepped back
# after it was written, a file system's coarse times) was read as written
# during the half when its time was compared with the clock.
touch -d "@$(( $(date +%s) + 3600 ))" "$sd/eDP-1.json"
check "  ... nor one whose time is ahead of the clock" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); test -z "$(MOTION_STATE=$2 changed_since "$s0")"' _ "$BENCH" "$sd"
st eDP-1 "$mv_ok"
check "  ... a report that appears during the half is named" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); printf "{\"screen\":\"DP-3\",\"mode\":\"moving\",\"ticking\":true}\n" >"$2/DP-3.json"; r=$(MOTION_STATE=$2 changed_since "$s0"); rm -f "$2/DP-3.json"; test "$r" = DP-3' _ "$BENCH" "$sd"
check "  ... a half whose report changed is INVALID" grep -q 'its state changed during the half' "$BENCH"
# Greptile on #421: a screen unplugged during a half changes what the GPU
# draws, so its report (marked gone as it goes, or no longer shown by
# Hyprland) still counts as a change; only the verdict skips it.
st eDP-1 "$mv_ok"
touch -d '2000-01-01' "$sd/eDP-1.json"
st HDMI-A-1 "${mv_ok//eDP-1/HDMI-A-1}"
check "  ... a screen marked gone during the half is named" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); touch -d "2001-01-01" "$2/HDMI-A-1.json"; printf "{\"screen\":\"HDMI-A-1\",\"mode\":\"gone\",\"ticking\":false}\n" >"$2/HDMI-A-1.json"; test "$(MOTION_BENCH_SCREENS=eDP-1 MOTION_STATE=$2 changed_since "$s0")" = HDMI-A-1' _ "$BENCH" "$sd"
st HDMI-A-1 "${mv_ok//eDP-1/HDMI-A-1}"
check "  ... and one written during it that Hyprland no longer shows" bash -c 'source "$1"; s0=$(MOTION_STATE=$2 reports_state); touch -d "2001-01-01" "$2/HDMI-A-1.json"; test "$(MOTION_BENCH_SCREENS=eDP-1 MOTION_STATE=$2 changed_since "$s0")" = HDMI-A-1' _ "$BENCH" "$sd"
check "  ... while the verdict reads only the screens shown" bash -c 'source "$1"; v=$(MOTION_BENCH_SCREENS=eDP-1 MOTION_STATE=$2 motion_verdict moving 0); test "${v%% *}" = ok && ! grep -q HDMI <<<"$v"' _ "$BENCH" "$sd"
rm -f "$sd/HDMI-A-1.json"
st eDP-1 "$mv_ok"
mkdir -p "$bh/icfg/simurvan"
printf '{"motion":"moving"}\n' >"$bh/icfg/simurvan/wallpaper.json"
own
check "  ... a run whose report is rewritten mid-half prints INVALID, exit 3, settings back" "${AS[@]}" bash -c '
    s=$1/istate; mkdir -p "$s"
    w() { printf "{\"screen\":\"eDP-1\",\"kind\":\"shader\",\"mode\":\"%s\",\"ticking\":%s}\n" "$1" "$2" >"$s/eDP-1.json"; }
    w moving true
    ( sleep 0.5; w frozen false; sleep 0.3; w moving true; sleep 0.7; w still false ) &
    XDG_CONFIG_HOME=$1/icfg MOTION_STATE=$s MOTION_BENCH_SINCE=0 MOTION_BENCH_SCREENS=eDP-1 MOTION_BENCH_WAIT=2 MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >"$1/iout" 2>&1
    r=$?; wait
    ((r == 3)) && grep -q "INVALID: the moving half" "$1/iout" && grep -qx "{\"motion\":\"moving\"}" "$1/icfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
# A stand-in shell writes the report only when the setting changes; a
# screen goes from Hyprland's list during the moving half and no report
# says so (a shell that did not mark it gone): still INVALID.
own
fail_before=$FAIL
check "  ... a run whose screens change mid-half (no report written) prints INVALID, exit 3, settings back" "${AS[@]}" bash -c '
    unset MOTION_BENCH_SCREENS
    s=$1/sstate; mkdir -p "$s"
    printf "eDP-1 HDMI-A-1\n" >"$1/scr"
    # Still before the run, so the stand-in reports moving only when the
    # bench starts its moving half.
    printf "{\"motion\":\"still\"}\n" >"$1/icfg/simurvan/wallpaper.json"
    # The still report is written here, before the stand-in starts: a
    # stand-in that had not written its first report when the bench first
    # looked left the bench "unverified" (nothing reported), so it measured
    # at once and the moving report then landed mid-half, read as a state
    # change (flaky on main 7e7cdf0e and on 3151a314). Now the first
    # look of the bench always finds a report, and waits for the moving one.
    printf "{\"screen\":\"eDP-1\",\"kind\":\"shader\",\"mode\":\"still\",\"ticking\":false}\n" >"$s/eDP-1.json"
    shell() { local was=still m
        while :; do
            m=$(grep -o "\"motion\":\"[a-z]*\"" "$1/icfg/simurvan/wallpaper.json" 2>/dev/null | cut -d\" -f4)
            if [[ -n $m && $m != "$was" ]]; then
                if [[ $m == moving ]]; then t=true; else t=false; fi
                # Armed before the report, so it is armed when the half starts.
                [[ $m == moving ]] && : >"$1/drop-armed"
                printf "{\"screen\":\"eDP-1\",\"kind\":\"shader\",\"mode\":\"%s\",\"ticking\":%s}\n" "$m" "$t" >"$s/eDP-1.json"
                # The screen goes once the moving half has begun to
                # measure: a stand-in pgrep drops it at the measure'"'"'s
                # first look at the shell (qs_ticks), after the half'"'"'s
                # screens were read. Any fixed delay raced a slow runner
                # (flaky on main fbf31c2d, and again on CI for #463).
                was=$m
            fi
            sleep 0.05
        done; }
    real=$(command -v pgrep); mkdir -p "$1/pbin"
    printf "#!/bin/sh\nif [ \"\$*\" = \"-x qs\" ] && [ -e \"%s\" ]; then rm -f \"%s\"; printf \"eDP-1\\\\n\" >\"%s\"; fi\nexec %s \"\$@\"\n" "$1/drop-armed" "$1/drop-armed" "$1/scr" "$real" >"$1/pbin/pgrep"
    chmod 0755 "$1/pbin/pgrep"
    rm -f "$1/drop-armed"
    # The bench waits up to MOTION_BENCH_WAIT for the stand-in to report
    # the moving half; on a slow runner 2 s was not always enough, and the
    # run then stopped as "not moving" before any screen changed. The wait
    # only bounds the run: a prompt stand-in ends it as soon as it reports.
    shell "$1" & sh=$!
    PATH=$1/pbin:$PATH HYPR_SCREENS=$1/scr XDG_CONFIG_HOME=$1/icfg MOTION_STATE=$s MOTION_BENCH_SINCE=0 MOTION_BENCH_WAIT=10 MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=3 MOTION_BENCH_SETTLE=0 "$2" >"$1/sout" 2>&1
    r=$?; kill "$sh"; wait
    if ((r == 3)) && grep -q "INVALID: the moving half" "$1/sout" && grep -q "screens changed" "$1/sout" && grep -qx "{\"motion\":\"still\"}" "$1/icfg/simurvan/wallpaper.json"; then exit 0; fi
    echo "exit $r" >>"$1/sout"; exit 1' _ "$bh" "$BENCH"
((FAIL == fail_before)) || { echo "  the bench said:"; sed "s/^/    /" "$bh/sout"; }
# A whole run against a report that says frozen: stopped, non-zero, no
# rows, settings put back.
mkdir -p "$bh/vcfg/simurvan"
printf '{"motion":"moving","reduce_on_battery":false}\n' >"$bh/vcfg/simurvan/wallpaper.json"
st eDP-1 "$(sed 's/"mode":"moving"/"mode":"frozen"/; s/"ticking":true/"ticking":false/; s/"covered":false/"covered":true/' <<<"$mv_ok")"
own
check "  ... a run whose moving half is frozen stops, non-zero, no rows, settings back" "${AS[@]}" bash -c '
    ! XDG_CONFIG_HOME=$1/vcfg MOTION_STATE=$1/state MOTION_BENCH_SINCE=0 MOTION_BENCH_WAIT=1 MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=0 "$2" >"$1/vout" 2>&1 &&
    ! grep -q "^moving " "$1/vout" && grep -q covered "$1/vout" &&
    grep -qx "{\"motion\":\"moving\",\"reduce_on_battery\":false}" "$1/vcfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
# CodeRabbit on #421: a half that began verified and loses its reports (one
# marked gone while it settles, or one removed while it measures, neither
# seen by changed_since) is INVALID, not a plain row.
mkdir -p "$bh/gcfg/simurvan"
printf '{"motion":"moving"}\n' >"$bh/gcfg/simurvan/wallpaper.json"
own
check "  ... a run whose report goes during the settle prints INVALID, exit 3, settings back" "${AS[@]}" bash -c '
    s=$1/gstate; mkdir -p "$s"
    printf "{\"screen\":\"eDP-1\",\"kind\":\"shader\",\"mode\":\"moving\",\"ticking\":true}\n" >"$s/eDP-1.json"
    ( sleep 0.5; printf "{\"screen\":\"eDP-1\",\"mode\":\"gone\",\"ticking\":false}\n" >"$s/eDP-1.json" ) &
    XDG_CONFIG_HOME=$1/gcfg MOTION_STATE=$s MOTION_BENCH_SINCE=0 MOTION_BENCH_SCREENS=eDP-1 MOTION_BENCH_WAIT=1 MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=1 MOTION_BENCH_SETTLE=2 "$2" >"$1/gout" 2>&1
    r=$?; wait
    ((r == 3)) && grep -q "INVALID: the moving half" "$1/gout" && grep -qx "{\"motion\":\"moving\"}" "$1/gcfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
own
check "  ... a run whose report is removed while it measures prints INVALID, exit 3, settings back" "${AS[@]}" bash -c '
    s=$1/rmstate; mkdir -p "$s"
    printf "{\"screen\":\"eDP-1\",\"kind\":\"shader\",\"mode\":\"moving\",\"ticking\":true}\n" >"$s/eDP-1.json"
    ( sleep 0.7; rm -f "$s/eDP-1.json" ) &
    XDG_CONFIG_HOME=$1/gcfg MOTION_STATE=$s MOTION_BENCH_SINCE=0 MOTION_BENCH_SCREENS=eDP-1 MOTION_BENCH_WAIT=1 MOTION_BENCH_SYS=$1/sys MOTION_BENCH_SECONDS=2 MOTION_BENCH_SETTLE=0 "$2" >"$1/rmout" 2>&1
    r=$?; wait
    ((r == 3)) && grep -q "INVALID: the moving half" "$1/rmout" && grep -qx "{\"motion\":\"moving\"}" "$1/gcfg/simurvan/wallpaper.json"' _ "$bh" "$BENCH"
check "  ... a run with no report says UNVERIFIED" bash -c 'grep -q UNVERIFIED "$1/out"' _ "$bh"
check "  ... and says rc6 busy is not render load, and how to get Render/3D" bash -c 'grep -q "not render load" "$1/out" && grep -q "intel-gpu-tools" "$1/out"' _ "$bh"
rm -rf -- "$bh"
# Greptile on #421: the picture comes back at once when the moving layer
# goes (its fade is only for a picture decoded, not for being uncovered;
# ADR 0404: a fade while covered lands at once, never later).
check "the picture's fade does not follow the cover" bash -c '! grep -q covering "$1" && grep -qF "onVisibleChanged: settle()" "$1" && grep -qF "return Theme.reducedMotion || !root.visible ? 0 : ms;" "$1"' _ "$ROOT/shell/bar/WallpaperPicture.qml"

echo "theme motion: $PASS passed, $FAIL failed"
((FAIL == 0))
