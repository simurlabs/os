#!/usr/bin/env bash
# The Themes room (ADR 0251), read from the files themselves:
#  - SUPER+SHIFT+T, the menu's Themes and the menu's theme tile open it;
#    the shell answers `themes` over IPC;
#  - it is made once per screen and only shown, like the menu;
#  - moving along the row tries a theme on the whole shell (Theme wears
#    it), Enter keeps it through `simurvan appearance`, Esc and closing put
#    the theme in use back;
#  - the themes come from `simurvan theme list --json`, never a list of
#    its own; a theme's shell colours are rendered once and kept;
#  - its motion is render-thread animators only, no blur, no script on a
#    timer; its outer corners are square;
#  - Appearance no longer chooses the theme, the accent or By hour; it
#    opens the room.
set -uo pipefail
ROOT=${THEMES_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}

python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
def n(t):
    return re.sub(r"\s+", " ", t)
passed, fails = [0], []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

shell = n(rd("shell/shell.qml"))
ui = n(rd("shell/services/Ui.qml"))
menu = n(rd("shell/services/Menu.qml"))
la = n(rd("shell/launcher/Launcher.qml"))
room = n(rd("shell/launcher/appearance/ThemeRoom.qml"))
svc = n(rd("shell/services/Themes.qml"))
theme = n(rd("shell/services/Theme.qml"))
card = n(rd("shell/components/ThemeCard.qml"))
apv = n(rd("shell/launcher/appearance/AppearanceView.qml"))
main = rd("crates/simurvan-cli/src/main.rs")
try:
    acts = json.loads(rd("system/usr/share/simurvan/actions.json")).get("actions", [])
except ValueError:
    acts = []
a = next((x for x in acts if x.get("id") == "shell:themes"), {})

# Reaching it.
ok("SUPER+SHIFT+T opens the Themes room", a.get("key") == ["SUPER", "SHIFT", "T"] and a.get("bind") == "SHIFT + T" and a.get("do") == "shell:themes")
ok("the menu lists Themes under Style", a.get("group") == "style" and a.get("title") == "Themes")
ok("the shell answers `themes` over IPC", "function themes(): void { Ui.themes(); }" in shell)
ok("the menu's Themes opens the room", 'name === "themes") Ui.themes();' in menu)
ok("the menu's theme tile opens the room", re.search(r'if \(id === "theme"\) \{\s*Ui\.themes\(\);', la) is not None)
ok("KEYBINDINGS.md names the key", "`SUPER+SHIFT+T`" in rd("docs/KEYBINDINGS.md"))
ok("one surface at a time: the room closes the menu and a panel, and they close it",
   "root.launcherOpen = false; root.themesOpen = !root.themesOpen;" in ui
   and 'root.themesOpen = false; root.page = "";' in ui and "root.themesOpen = false; root.page = name;" in ui)

# Made once, shown.
# ADR 0333: on every screen, once the bar has drawn (shellRoot.rest).
ok("the room is made once on every screen", re.search(r'Variants \{\s*model: shellRoot\.rest \? Quickshell\.screens : \[\]\s*ThemeRoom \{\}', shell) is not None)
ok("closed, it is clear, under every window and takes no keys",
   "visible: true" in room and "mask: open ? null : closedMask" in room
   and "layer: open ? WlrLayer.Overlay : WlrLayer.Background" in room
   and "keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" in room)

# Greptile on #300: every other surface closes the room, however it opens
# (bar mode, the switcher, the menu by IPC, a panel, the keyboard page).
ok("any other surface opening closes the room",
   "onLauncherOpenChanged: { if (launcherOpen) closeRooms();" in ui
   and "onBarModeChanged: if (barMode) closeRooms()" in ui
   and "onSwitcherChanged: if (switcher) closeRooms()" in ui
   and 'onPageChanged: if (page !== "") closeRooms()' in ui
   and re.search(r"function closeRooms\(\) \{[^}]*root\.themesOpen = false;", ui) is not None)

# Trying on, keeping, putting back.
ok("Theme wears a theme tried on and keeps the one in use to put back",
   "property var worn: null" in theme and "function tryOn(d)" in theme and "function putBack()" in theme
   and "if (root.worn !== null) root.worn = d;" in theme)
ok("moving along the row tries the theme on", "win.tried = Themes.list[row.currentIndex].name; Themes.tryOn(win.tried);" in room)
ok("Enter keeps it, through simurvan appearance", "else win.keep();" in room and "Appearance.set({ theme: name, by_hour: false })" in svc and "Theme.keepWearing();" in svc)
ok("Esc puts the theme in use back", re.search(r'Key_Escape\) \{\s*win\.leave\(\);', room) is not None and "Themes.putBack(); Ui.themesOpen = false;" in room)
ok("closed any other way, the theme in use comes back", re.search(r'\} else \{ // Closed any way but Enter.{0,80}?Themes\.putBack\(\);', room) is not None)
# Greptile on #300: Enter on the theme in use after trying others puts
# the theme in use back (with its chosen accent), never the tried copy.
ok("keeping the theme already in use, or with nothing picked, puts it back as it is", re.search(r'function keep\(name\) \{ const picked = root\.picked; root\.wanted = ""; if \(!picked \|\| \(name === Appearance\.choice\.theme && !Appearance\.choice\.by_hour\)\) \{ Theme\.putBack\(\); return; \} Theme\.keepWearing\(\);', svc) is not None)
# Greptile on #300: a theme picked while its colours are still being
# rendered counts as picked, and a late render never undoes a choice.
ok("a theme still rendering counts as picked", 'readonly property bool picked: wanted !== "" || Theme.trying' in svc)
# Greptile on #300: an accent chosen while a theme is tried keeps that
# theme with the accent; By hour ends the trying first. Both show at once.
ok("an accent chosen while trying keeps the theme tried, with it", "function chooseAccent(name, accent)" in svc and "Appearance.set({ theme: name, by_hour: false, accent: accent })" in svc
   and "Appearance.set({ accent" not in room and room.count("Themes.chooseAccent(win.current.name") >= 3)
# Greptile on #300: with nothing tried, an accent is only an accent: By
# hour and the theme stay as they are.
ok("with nothing picked, an accent leaves the theme and By hour alone, and no late render follows", re.search(r'function chooseAccent\(name, accent\) \{ const picked = root\.picked; root\.wanted = ""; if \(!picked\) \{ Appearance\.set\(\{ accent: accent \}\); return; \}', svc) is not None)
ok("with By hour on, the room opens on the theme showing", "inUse: Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme" in room and "Themes.indexOf(win.inUse)" in room)
ok("By hour ends the trying first", "function toggleByHour() { root.putBack(); Appearance.set({ by_hour: !Appearance.choice.by_hour });" in svc
   and "Appearance.set({ by_hour" not in room and room.count("Themes.toggleByHour()") >= 2)
# Greptile on #300: the list read again on a later visit keeps the card
# the person moved to.
ok("a list read again keeps the theme the person moved to", "property string tried: \"\"" in room and "Themes.indexOf(win.tried !== \"\" ? win.tried : win.inUse)" in room
   and "win.tried = Themes.list[row.currentIndex].name;" in room)
ok("a theme is rendered for the shell once and kept", '["simurvan", "theme", "render", "quickshell", "--theme", name, "--chosen"]' in svc and "w[renderer.name] = { d: d, stamp: renderer.stamp };" in svc and "const r = root.worn[name]; if (r) { root.wear(r.d); return; }" in svc)
# Greptile on #465 (ADR 0378): a theme tried on wears the Appearance
# choices, settled as it will be kept, and its render is made again when
# the accent, Glass, corners or border change; a render made for choices
# since changed is not kept.
ok("a theme is tried on as it will be kept, rendered again when the choices change",
   "return [c.accent, c.glass, c.rounded, c.border].join(\"|\");" in svc
   and "if (root.wornLook !== root.look()) { root.worn = ({}); root.wornLook = root.look(); }" in svc
   and "renderer.look = root.look();" in svc
   and "if (renderer.look !== root.wornLook) return;" in svc)
ok("a key held down skips the themes between", "renderer.name === root.wanted" in svc and "root.render(root.wanted)" in svc)
ok("the window border chosen rides along while trying", "shape.window_border = now.shape.window_border" in svc)

# Where the themes come from.
ok("the themes come from `simurvan theme list --json --watch`", '["simurvan", "theme", "list", "--json", "--watch"]' in svc and "pub(crate) fn watch()" in rd("crates/simurvan-cli/src/theme_list.rs"))
# ADR 0398: a theme folder dropped in is in the room at once: the list is
# followed (one line of JSON per change), the watcher restarted if it stops.
ok("the room follows the list, line by line, and restarts its watcher",
   "running: true" in svc and "SplitParser { onRead: line => root.take(line) }" in svc
   and "onExited: again.start()" in svc and "lister.running = true; root.wait = Math.min(root.wait * 2, 300000);" in svc)
ok("no list of themes is written in QML", not re.search(r'id: "(night|porcelain|sunset)"', room + apv + svc))
ok("every built-in theme has a few words for the room",
   all(re.search(r'^description = "[^"]+"$', rd("themes/" + f + "/colors.toml"), re.M) for f in os.listdir(os.path.join(root, "themes"))))
ok("a card is drawn in its theme's colours, never the shell's", "root.c.base" in card and "root.c.accent" in card and "Theme.base" not in card)

# The look and the motion.
ok("the row turns under the theme tried, which stays in the middle", "PathView {" in room and "preferredHighlightBegin: 0.5" in room and "highlightMoveDuration: 0" in room)
ok("motion is render-thread animators only",
   re.search(r'\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation)\b', room + card) is None
   and "ScaleAnimator" in room and "OpacityAnimator" in room)
ok("no blur and no script on a timer", re.search(r'MultiEffect|FastBlur|GaussianBlur|blurEnabled|Timer \{', room + card) is None)
ok("square outer corners", re.search(r'\bradius:', room + card) is None)
ok("the room's words name no other system", "Themes" in room)

# ADR 0252: your own themes.
ok("the room marks your own themes, with no line on how to start one (ADR 0389)", "win.current.own ? \" · Yours\"" in room and "simurvan theme new <name>" not in room)
guide = rd("docs/THEMES.md")
ok("docs/THEMES.md shows how to make, check and send a theme",
   "simurvan theme new" in guide and "simurvan theme check" in guide and "~/.config/simurvan/themes" in guide
   and "themes/<name>/colors.toml" in guide and "[seed]" in guide and "BUILTIN" in guide and "THEMES" in guide)
ok("the CLI starts, finds and checks your own themes", "fn theme_new(" in main and "simurvan_theme::resolve_with(name, theme_spec::strict())" in main and "fn theme_check(only: Option<&str>, how: CheckHow)" in main)

# Greptile on #301, CodeRabbit on #414, Greptile on #484 and #486: a
# render is kept with its theme's stamp (a hash of what the theme is made
# from) and dropped when the list gives the theme another stamp or the
# name is gone; a render of a theme that changed meanwhile is not kept.
# The decisions are ThemesLogic.js's, run under node below.
tl = rd("crates/simurvan-cli/src/theme_list.rs")
ok("each card carries its theme's stamp", 'c["stamp"] = serde_json::json!(stamp_hash(&now, strict));' in tl)
ok("the list's renders are kept by ThemesLogic.kept", 'import "ThemesLogic.js" as Logic' in svc
   and "const k = Logic.kept(root.worn, l); if (k.dropped) root.worn = k.worn; if (Logic.lost(l, root.wanted)) root.putBack(); root.list = l;" in svc)
ok("a render remembers the stamp it started from", "renderer.stamp = Logic.stampOf(root.list, name); renderer.stale = false;" in svc)
ok("a render of a theme changed meanwhile is not kept, and is made again",
   "if (!Logic.current(root.list, renderer.name, renderer.stamp)) { renderer.stale = true; return; }" in svc
   and "if (Logic.again(root.list, root.wanted, root.worn, renderer.name, renderer.stale)) root.render(root.wanted);" in svc)

# Appearance.
ok("Appearance no longer chooses the theme, the accent or By hour", "component Swatch" not in apv and "Appearance.set({ by_hour" not in apv and "Appearance.set({ accent" not in apv)
ok("Appearance opens the Themes room", "onClicked: Ui.themes()" in apv)

print(f"shell themes: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
py=$?

# ThemesLogic.js under node (Greptile on #484 and #486): the cache's
# decisions as the shell runs them.
command -v node >/dev/null || { echo "missing: node"; exit 1; }
node - "$ROOT/shell/services/ThemesLogic.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
let src = "";
try { src = fs.readFileSync(process.argv[2], "utf8"); } catch (e) { ok("ThemesLogic.js is there", false); }
const ctx = {};
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\nthis.L = { stampOf, kept, current, again, lost };", ctx); }
catch (e) { ok("ThemesLogic.js loads: " + e, false); }
const L = ctx.L;
if (L) {
    const list = s => [{ name: "night", stamp: "n1" }, { name: "moss", own: true, stamp: s }];
    const worn = { night: { d: "N", stamp: "n1" }, moss: { d: "M", stamp: "m1" } };
    let k = L.kept(worn, list("m1"));
    ok("a list that changed nothing keeps every render", !k.dropped && k.worn.night.d === "N" && k.worn.moss.d === "M");
    k = L.kept(worn, list("m2"));
    ok("a theme whose stamp changed (its motion edited) loses its render, the others keep theirs",
       k.dropped && k.worn.moss === undefined && k.worn.night.d === "N");
    k = L.kept(worn, [{ name: "night", stamp: "n1" }]);
    ok("a theme gone from the list loses its render", k.dropped && k.worn.moss === undefined && k.worn.night.d === "N");
    k = L.kept({ night: { d: "N", stamp: "n1" } }, [{ name: "night", stamp: "n9" }]);
    ok("theme.strict or a built-in's own copy changing its stamp drops it too", k.dropped && Object.keys(k.worn).length === 0);
    ok("a render started from the stamp the list still gives is kept", L.current(list("m1"), "moss", "m1"));
    ok("a render of a theme changed while it rendered is not", !L.current(list("m2"), "moss", "m1"));
    ok("a render of a theme no longer listed is not", !L.current([{ name: "night", stamp: "n1" }], "moss", "m1"));
    ok("a render with no stamp to go by is not", !L.current([{ name: "moss" }], "moss", undefined));
    // Greptile on #484: a theme removed while it rendered is not rendered
    // again (over and over); one still listed is, when its render was stale.
    ok("a theme gone from the list is never rendered again", !L.again([{ name: "night", stamp: "n1" }], "moss", {}, "moss", true));
    ok("a theme still listed whose render was stale is rendered again", L.again(list("m2"), "moss", {}, "moss", true));
    ok("the theme just rendered is not rendered again", !L.again(list("m1"), "moss", {}, "moss", false));
    ok("another theme wanted meanwhile is rendered", L.again(list("m1"), "night", {}, "moss", false));
    ok("a theme with its render kept is not", !L.again(list("m1"), "night", { night: { d: "N", stamp: "n1" } }, "moss", false));
    ok("nothing wanted, nothing rendered", !L.again(list("m1"), "", {}, "moss", true));
    // Greptile on #484: the theme being tried, removed meanwhile, ends the
    // trying (the theme in use is put back), so Enter keeps nothing else.
    ok("a theme tried and then removed ends the trying", L.lost([{ name: "night", stamp: "n1" }], "moss"));
    ok("a theme tried and still listed does not", !L.lost(list("m2"), "moss"));
    ok("nothing tried, nothing ended", !L.lost([], ""));
}
console.log(`themes logic: ${passed} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
JS
js=$?
exit $(( py || js ))
