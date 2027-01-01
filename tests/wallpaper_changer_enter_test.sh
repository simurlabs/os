#!/usr/bin/env bash
# The wallpaper changer sets the desktop only on Enter (ADR 0416, Saman
# 2027-01-01): moving along the row (arrows, H L, Home End, letters typed,
# the pointer) changes only the chosen card; Enter or a click sets the
# picture, with the desktop's plain crossfade (instant with reduced
# motion); Esc closes with nothing changed. The Themes room still tries a
# theme on as it moves (ADR 0404).
#  - WallpaperCards.js under node: nothing is left for trying a picture;
#  - the wiring: the desktop draws the picture kept only, the room sets
#    it on kept alone, no trying state anywhere in the shell, the
#    crossfade, the Themes room unchanged, and the docs.
#
#   tests/wallpaper_changer_enter_test.sh
#
# Needs node.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "wallpaper_changer_enter_test: missing: node" >&2; exit 1; }

node - "$ROOT/shell/services/WallpaperCards.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
const ctx = {};
vm.createContext(ctx);
try {
    vm.runInContext(fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*$/m, "") +
        "\nthis.names = [typeof cards, typeof keptValue, typeof lost];", ctx);
} catch (e) { ok("WallpaperCards.js loads: " + e, false); }
const n = ctx.names || [];
ok("the cards and what Enter keeps are there", n[0] === "function" && n[1] === "function");
ok("nothing is left for a picture being tried (no lost())", n[2] === "undefined");
console.log(`wallpaper changer enter: ${passed} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
JS
js=$?

python3 - "$ROOT" <<'PY'
import re, subprocess, sys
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

wp = rd("shell/bar/Wallpaper.qml")
ok("the desktop draws the picture kept, nothing tried over it", "readonly property string picture: Appearance.picture" in wp)
shell_files = [f for f in subprocess.run(["git", "-C", root, "ls-files", "shell"], capture_output=True, text=True).stdout.split() if f.endswith((".qml", ".js"))]
ok("no trying state for the wallpaper anywhere in the shell", not any("wallpaperTried" in rd(f) for f in shell_files))
room = rd("shell/launcher/appearance/WallpaperRoom.qml")
ok("the room does nothing when the chosen card moves", "onTried" not in room)
ok("  ... Enter (or a click, ADR 0419) keeps, Esc leaves", "onKept: i => room.keep(i)" in room and "onPutBack: room.leave()" in room and "keepOnClick: true" in room)
ok("  ... keeping sets the Appearance wallpaper, once, when it differs", re.search(r"function keep\(i\) \{.*?if \(value !== Appearance\.wallpaper\)\s*Appearance\.set\(\{\s*wallpaper: value\s*\}\);", room, re.S) is not None)
ok("  ... the big card still shows the chosen picture", "pictureOf: c => c.path" in room)
pic = rd("shell/bar/WallpaperPicture.qml")
ok("the set picture crossfades (150 ms), instant with reduced motion", "readonly property int changeFade: 150" in pic and "Theme.reducedMotion ||" in pic)
themes = rd("shell/launcher/appearance/ThemeRoom.qml")
ok("the Themes room still tries a theme on as it moves", "onTried:" in themes)
ok("  ... and a click there still only chooses (ADR 0419)", "keepOnClick" not in themes)
kb = rd("docs/KEYBINDINGS.md")
ok("KEYBINDINGS.md: arrows choose, Enter sets", re.search(r"`SUPER\+CTRL\+Space` \| `shell:wallpapers` \|[^\n]*Enter sets it[^\n]*ADR 0416", kb) is not None and "tries each picture on the desktop" not in kb)
ok("ADR 0416 is written and indexed", rd("docs/adr/0416-the-wallpaper-changer-sets-on-enter.md") != "" and "[0416](0416-the-wallpaper-changer-sets-on-enter.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so", "ADR 0416" in rd("CHANGELOG.md"))
print(f"wallpaper changer enter wiring: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
py=$?

((js == 0 && py == 0)) && echo "wallpaper changer enter: passed"
((js == 0 && py == 0))
