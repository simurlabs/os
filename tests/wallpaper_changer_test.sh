#!/usr/bin/env bash
# The wallpaper changer (ADR 0405): SUPER+CTRL+Space opens a row of
# picture cards over the veiled desktop, the same PickerStage and CardRow
# as the Themes room (ADR 0404), so the same look and the same keys:
# letters typed filter with no box, the arrows try a picture on, Enter
# keeps it, Esc puts the one in use back.
#  - WallpaperCards.js under node: the theme's own pictures and one's own
#    pictures are separate groups, never mixed and each picture once; the
#    names cards are found by; what Enter keeps (the theme's own picture
#    follows the theme, any other is pinned); a picture tried whose card
#    went is lost;
#  - the wiring: the key in actions.json (read by hypr/keys.lua and the
#    Keys panel), the IPC call, the menu, one surface at a time, the
#    desktop showing a picture tried before the one kept, and the docs.
#
#   tests/wallpaper_changer_test.sh
#
# Needs node.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "wallpaper_changer_test: missing: node" >&2; exit 1; }

node - "$ROOT/shell/services/WallpaperCards.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
let src = "";
try { src = fs.readFileSync(process.argv[2], "utf8"); } catch (e) { ok("WallpaperCards.js is there", false); }
const ctx = {};
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\nthis.W = { cards, title, words, keptValue, lost };", ctx); }
catch (e) { ok("WallpaperCards.js loads: " + e, false); }
const W = ctx.W;
if (W) {
    const themed = ["/usr/share/simurvan/themes/moss/wallpapers/1-moss.jpg", "/usr/share/simurvan/themes/moss/wallpapers/2-fern_light.jpg"];
    const own = ["/home/s/Pictures/Wallpapers/dune.webp", "/home/s/Pictures/cat.PNG", themed[0], "/home/s/Pictures/cat.PNG"];
    const c = W.cards(themed, own, "Moss");
    ok("the theme's pictures first, in order, then one's own", c.map(x => x.path).join(",") ===
       [themed[0], themed[1], own[0], own[1]].join(","));
    ok("each card says which group it is in", c.map(x => x.from).join(",") === "theme,theme,own,own");
    ok("a picture is in one group only, and once", new Set(c.map(x => x.path)).size === c.length);
    ok("the theme's group is named for the theme, one's own is Yours", c[0].group === "Moss" && c[2].group === "Yours");
    ok("a card is named from its file: no number, no ending, words spaced", c[0].name === "Moss" && c[1].name === "Fern light" && c[3].name === "Cat");
    ok("the title says the name and the group", W.title(c[1]) === "Fern light · Moss" && W.title(c[2]) === "Dune · Yours");
    ok("a card is found by its name, its group and its file name", JSON.stringify(W.words(c[2])) === JSON.stringify(["Dune", "Yours", "dune.webp"]));
    ok("no pictures anywhere: no cards", W.cards([], [], "Moss").length === 0);
    ok("no theme pictures: only one's own, still Yours", W.cards(undefined, [own[0]], "Moss").map(x => x.from).join() === "own");
    ok("Enter on the theme's own picture follows the theme (kept as empty)", W.keptValue(themed[0], themed[0]) === "");
    ok("Enter on any other picture pins it", W.keptValue(own[0], themed[0]) === own[0] && W.keptValue(themed[1], themed[0]) === themed[1]);
    ok("a picture tried whose card went is lost", W.lost(c.slice(1), themed[0]) === true && W.lost([], own[0]) === true);
    ok("  ... one still there, or none tried, is not", W.lost(c, own[1]) === false && W.lost(c, "") === false && W.lost([], "") === false);
}
console.log(`wallpaper cards: ${passed} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
JS
js=$?

python3 - "$ROOT" <<'PY'
import json, re, sys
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

acts = json.loads(rd("system/usr/share/simurvan/actions.json") or '{"actions": []}')["actions"]
wp = [a for a in acts if a.get("id") == "shell:wallpapers"]
a = wp[0] if wp else {}
ok("actions.json: shell:wallpapers on SUPER+CTRL+Space", a.get("key") == ["SUPER", "CTRL", "Space"] and a.get("bind") == "CTRL + Space" and a.get("do") == "shell:wallpapers")
ok("  ... in the Keys panel's System group, found by wallpaper words", a.get("keys") == "system" and all(w in a.get("words", "") for w in ("wallpaper", "background", "picture")))
ok("  ... and no other action takes CTRL + Space", sum(1 for x in acts if x.get("bind") == "CTRL + Space") == 1)
ok("hypr/keys.lua binds every action's key from actions.json, the changer's named", "shell:wallpapers" in rd("system/usr/share/simurvan/hypr/keys.lua") and 'hl.bind(key(a.bind), d' in rd("system/usr/share/simurvan/hypr/keys.lua"))
shell = rd("shell/shell.qml")
ok("shell.qml holds the room and answers the IPC call", "PickerRooms {}" in shell and "WallpaperRoom { anchors.fill: parent open: Ui.wallpapersOpen && win.onThisScreen }" in re.sub(r"\s+", " ", rd("shell/launcher/appearance/PickerRooms.qml")) and "function wallpapers(): void { Ui.wallpapers(); }" in shell)
ok("the menu opens it", 'name === "wallpapers") Ui.wallpapers();' in rd("shell/services/Menu.qml"))
ui = rd("shell/services/Ui.qml")
ok("one room at a time: the changer closes the Themes room, and the other way", "root.themesOpen = false;\n        root.wallpapersOpen = !root.wallpapersOpen;" in ui and "root.wallpapersOpen = false;\n        root.launcherOpen = false;\n        root.themesOpen = !root.themesOpen;" in ui)
ok("  ... and any other surface closes it", re.search(r"function closeRooms\(\) \{[^}]*root\.wallpapersOpen = false;", ui) is not None)
ok("the desktop shows a picture tried before the one kept", "Ui.wallpaperTried !== \"\" ? Ui.wallpaperTried : Appearance.wallpaper !== \"\" ? Appearance.wallpaper : Theme.wallpaper" in rd("shell/bar/Wallpaper.qml"))
room = rd("shell/launcher/appearance/WallpaperRoom.qml")
ok("the room is the shared stage (same look, same keys)", "PickerStage {" in room and "import \"../../services/WallpaperCards.js\" as Cards" in room)
ok("  ... it opens on the picture in use, by its path", "keyOf: c => c.path" in room and "stage.begin(room.inUse);" in room)
ok("  ... arrows try on, Enter keeps, Esc puts back", "onTried: i => Ui.wallpaperTried = stage.items[i].path" in room and "onKept: i => room.keep(i)" in room and "onPutBack: room.leave()" in room)
ok("  ... the theme's pictures and one's own, apart", "readonly property var cards: Cards.cards(room.themePictures, Appearance.ownPictures, room.themeName)" in room and "items: room.cards" in room)
ok("  ... of the theme on the desktop (the applied file), the choice only until it is read", "readonly property string themeInUse: Theme.data.name || (Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme)" in room)
ok("  ... a picture tried whose card went is put back", "onCardsChanged: {" in room and "if (Cards.lost(room.cards, Ui.wallpaperTried))" in room)
ok("  ... a picture tried is put back however the room closes", "Ui.wallpaperTried = \"\";" in room)
ok("Appearance reads one's own pictures apart from the themes'", "root.ownPictures = j.own_pictures || [];" in rd("shell/services/Appearance.qml"))
kb = rd("docs/KEYBINDINGS.md")
ok("KEYBINDINGS.md lists SUPER+CTRL+Space", re.search(r"`SUPER\+CTRL\+Space` \| `shell:wallpapers` \| the wallpaper changer", kb) is not None)
ok("ADR 0405 is written and indexed", rd("docs/adr/0405-the-wallpaper-changer-is-the-same-row.md") != "" and "[0405](0405-the-wallpaper-changer-is-the-same-row.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so", "ADR 0405" in rd("CHANGELOG.md"))
print(f"wallpaper changer wiring: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
py=$?

((js == 0 && py == 0)) && echo "wallpaper changer: passed"
((js == 0 && py == 0))
