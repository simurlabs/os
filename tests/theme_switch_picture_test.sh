#!/usr/bin/env bash
# Switching theme shows the new theme's own picture (ADR 0415).
#  - AppearanceLogic.js under node: choosing another theme lets go of the
#    picture chosen before (the theme's own follows), unless the same
#    change chooses a picture; the same theme again keeps it; a picture
#    from another theme's folder is never the desktop's, whatever the file
#    still holds; a theme tried in the Themes room shows its own picture;
#    and, with MotionLogic.js, Saman's case: a Gruvbox picture still kept
#    while Tokyo Night is worn gives Tokyo Night's picture and its film;
#  - the wiring: Appearance.set goes through that rule, the desktop, the
#    wallpaper changer and the Display page show Appearance.picture, and
#    the docs.
#  - The same switch rule in Rust (`appearance_panel::changed`) is held
#    by its own unit tests.
#
#   tests/theme_switch_picture_test.sh
#
# Needs node.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "theme_switch_picture_test: missing: node" >&2; exit 1; }

node - "$ROOT/shell/services/AppearanceLogic.js" "$ROOT/shell/services/MotionLogic.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
const load = (file, names) => {
    const ctx = {};
    vm.createContext(ctx);
    try {
        const src = fs.readFileSync(file, "utf8").replace(/^\.pragma library\s*$/m, "");
        vm.runInContext(src + "\nthis.X = { " + names.join(", ") + " };", ctx);
    } catch (e) { ok(file + " loads: " + e, false); return null; }
    return ctx.X;
};
const A = load(process.argv[2], ["changed", "themeOf", "picture", "themeAt"]);
const M = load(process.argv[3], ["films", "kind"]);
const gruvbox = "/home/s/.config/simurvan/themes/gruvbox/wallpapers/1-forest.jpg";
const snow = "/home/s/.config/simurvan/themes/tokyo-night/wallpapers/3-snow-gate.jpg";
const canal = "/home/s/.config/simurvan/themes/tokyo-night/wallpapers/1-moonlit-canal.jpg";
const soar = "/usr/share/simurvan/themes/soar/wallpapers/1-soar.jpg";
const mine = "/home/s/Pictures/Wallpapers/dune.webp";
if (A) {
    const kept = { theme: "gruvbox", by_hour: false, wallpaper: gruvbox, accent: "theme" };
    const noon = 12 * 60, late = 23 * 60;
    const sw = A.changed(kept, { theme: "tokyo-night", by_hour: false }, noon);
    ok("choosing another theme lets go of the picture chosen before", sw.theme === "tokyo-night" && sw.wallpaper === "");
    ok("  ... one's own picture too: the new theme's own picture shows", A.changed(Object.assign({}, kept, { wallpaper: mine }), { theme: "tokyo-night" }, noon).wallpaper === "");
    ok("  ... the rest of the choice stays", sw.accent === "theme" && sw.by_hour === false);
    ok("  ... the choice it came from is not changed", kept.wallpaper === gruvbox && kept.theme === "gruvbox");
    ok("the same theme again keeps the picture", A.changed(kept, { theme: "gruvbox", by_hour: false }, noon).wallpaper === gruvbox);
    ok("a theme and a picture chosen together keep that picture", A.changed(kept, { theme: "tokyo-night", wallpaper: snow }, noon).wallpaper === snow);
    ok("a change with no theme keeps the picture", A.changed(kept, { accent: "teal" }, noon).wallpaper === gruvbox);
    // Greptile on #509: with By hour on, the theme switched from is the
    // one showing (Night at night), as the Themes room shows while trying.
    const byHour = { theme: "sunset", by_hour: true, day_from: "07:00", night_from: "19:00", wallpaper: mine };
    ok("with By hour on, Night showing: choosing Sunset lets go of the picture (as tried)", A.themeAt(byHour, late) === "night" && A.changed(byHour, { theme: "sunset", by_hour: false }, late).wallpaper === "");
    ok("  ... choosing Night, the theme showing, keeps it (as tried)", A.changed(byHour, { theme: "night", by_hour: false }, late).wallpaper === mine);
    ok("a picture chosen alone is kept", A.changed(kept, { wallpaper: mine }, noon).wallpaper === mine);

    ok("a theme's picture is known by its folder, one's own or built in", A.themeOf(gruvbox) === "gruvbox" && A.themeOf(soar) === "soar");
    ok("  ... one's own picture is no theme's", A.themeOf(mine) === "" && A.themeOf("") === "" && A.themeOf("/x/themes/a/b.jpg") === "");
    ok("a Gruvbox picture still kept is not shown over Tokyo Night: its own picture is", A.picture(gruvbox, "tokyo-night", canal, false) === canal);
    ok("  ... nor a built-in theme's over another", A.picture(soar, "tokyo-night", canal, false) === canal);
    ok("a picture of the theme worn stays (across restarts)", A.picture(snow, "tokyo-night", canal, false) === snow);
    ok("one's own picture stays", A.picture(mine, "tokyo-night", canal, false) === mine);
    ok("none chosen: the theme's own picture, or its colour", A.picture("", "tokyo-night", canal, false) === canal && A.picture("", "night", "", false) === "");
    ok("a theme tried in the Themes room shows its own picture", A.picture(mine, "tokyo-night", canal, true) === canal && A.picture(snow, "tokyo-night", canal, true) === canal);
}
if (A && M) {
    // Saman, 2027-01-01 14:05: Gruvbox to his Tokyo Night, a theme-wide
    // loop.mp4; the desktop kept Gruvbox's forest, still.
    const bg = { kind: "video", films: { intro: "", loop: "/home/s/.config/simurvan/themes/tokyo-night/loop.mp4" }, films_by_stem: {}, picture: canal };
    const shown = A.picture(gruvbox, "tokyo-night", canal, false);
    ok("after the switch the desktop plays Tokyo Night's film over its picture", M.kind(bg, shown, canal) === "video" && M.films(bg, shown, canal).loop.endsWith("/loop.mp4"));
    ok("  ... and another Tokyo Night picture chosen is still shown still (ADR 0414)", M.kind(bg, A.picture(snow, "tokyo-night", canal, false), canal) === "still");
}
console.log(`theme switch picture: ${passed} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
JS
js=$?

python3 - "$ROOT" <<'PY'
import re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(f"{root}/{p}", encoding="utf-8").read()
    except OSError:
        return ""
passed = failed = 0
def ok(name, cond):
    global passed, failed
    print(("ok   " if cond else "FAIL ") + name)
    if cond: passed += 1
    else: failed += 1

app = rd("shell/services/Appearance.qml")
ok("Appearance.set goes through the switch rule, at this minute", "const next = Logic.changed(root.choice, change, root.minutesOf(new Date()));" in app)
ok("  ... the minute By hour reads too", "const d = new Date();\n        const now = root.minutesOf(d);" in app)
ok("  ... and what it lets go of is kept too", "root.pending = Object.assign({}, root.pending, change, next.wallpaper !== root.choice.wallpaper ? { wallpaper: next.wallpaper } : {});" in app)
ok("Appearance.picture: the picture the desktop shows, by the rule", re.search(r"readonly property string picture: Logic\.picture\(root\.wallpaper, Theme\.data\.name \|\| \"\", Theme\.wallpaper, Theme\.trying && Theme\.worn !== null && Theme\.worn\.name !== Theme\.data\.name\)", app) is not None)
ok("the desktop shows Appearance.picture", "Appearance.picture" in rd("shell/bar/Wallpaper.qml") and "Appearance.wallpaper" not in rd("shell/bar/Wallpaper.qml"))
ok("the wallpaper changer opens on it", "readonly property string inUse: Appearance.picture" in rd("shell/launcher/appearance/WallpaperRoom.qml"))
ok("the Display page's small picture is it", "readonly property string picture: Appearance.picture" in rd("shell/panels/display/DisplayPage.qml"))
ok("ADR 0415 is written and indexed", rd("docs/adr/0415-switching-theme-shows-its-own-picture.md") != "" and "[0415](0415-switching-theme-shows-its-own-picture.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so", "ADR 0415" in rd("CHANGELOG.md"))
print(f"theme switch picture wiring: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
py=$?

((js == 0 && py == 0)) && echo "theme switch picture: passed"
((js == 0 && py == 0))
