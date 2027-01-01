#!/usr/bin/env bash
# The Themes room (ADR 0251, 0404), read from the files themselves:
#  - SUPER+SHIFT+T, the menu's Themes and the menu's theme tile open it;
#    the shell answers `themes` over IPC;
#  - it is made once per screen and only shown, like the menu;
#  - moving along the row tries a theme on the whole shell (Theme wears
#    it), Enter keeps it through `simurvan appearance`, Esc and closing put
#    the theme in use back;
#  - the themes come from `simurvan theme list --json`, never a list of
#    its own; a theme's shell colours are rendered once and kept;
#  - the row (shell/components/CardRow.qml, PickerStage.qml) shows each
#    theme's preview, else its wallpaper, with its palette strip, and only
#    the chosen card's name: no header, words, key hints, accents or By
#    hour; letters typed find a theme (CardsLogic.js, run under node);
#  - its motion is render-thread animators only, no blur, no script on a
#    timer; its corners are square;
#  - Appearance chooses the accent and By hour (through Themes, never
#    Appearance.set itself) and opens the room for the theme.
# The keys themselves are driven in tests/theme_switcher_keys_test.sh.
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
stage = n(rd("shell/components/PickerStage.qml"))
row = n(rd("shell/components/CardRow.qml"))
svc = n(rd("shell/services/Themes.qml"))
theme = n(rd("shell/services/Theme.qml"))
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
# ADR 0413: in the window it shares with the wallpaper changer.
rooms = n(rd("shell/launcher/appearance/PickerRooms.qml"))
ok("the room is made once on every screen", re.search(r'Variants \{\s*model: shellRoot\.rest \? Quickshell\.screens : \[\]\s*PickerRooms \{\}', shell) is not None
   and "ThemeRoom { anchors.fill: parent open: Ui.themesOpen && win.onThisScreen }" in rooms)
ok("closed, it is clear, under every window and takes no keys",
   "visible: true" in rooms and "mask: open ? null : closedMask" in rooms
   and "layer: open ? WlrLayer.Overlay : WlrLayer.Background" in rooms
   and "keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" in rooms
   and "visible: room.open" in room)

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
ok("moving along the row tries the theme on", "stage.go(row.at + 1);" in stage and "row.turnTo(pos); stage.tried(stage.order[row.at]);" in stage and "onTried: i => Themes.tryOn(Themes.list[i].name)" in room)
ok("Enter keeps it, through simurvan appearance", "if (stage.order.length > 0) stage.kept(stage.order[row.at]);" in stage and "onKept: i => room.keep(i)" in room and "if (t) Themes.keep(t.name); Ui.themesOpen = false;" in room
   and "Appearance.set({ theme: name, by_hour: false })" in svc and "Theme.keepWearing();" in svc)
ok("Esc clears the letters typed, then puts the theme in use back", re.search(r'Key_Escape\) \{\s*if \(stage\.typed !== ""\) stage\.typed = ""; else stage\.putBack\(\);', stage) is not None
   and "onPutBack: room.leave()" in room and "Themes.putBack(); Ui.themesOpen = false;" in room)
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
   and "Appearance.set({ accent" not in apv and "Themes.chooseAccent(Appearance.choice.theme, list[i].id);" in apv)
# Greptile on #300: with nothing tried, an accent is only an accent: By
# hour and the theme stay as they are.
ok("with nothing picked, an accent leaves the theme and By hour alone, and no late render follows", re.search(r'function chooseAccent\(name, accent\) \{ const picked = root\.picked; root\.wanted = ""; if \(!picked\) \{ Appearance\.set\(\{ accent: accent \}\); return; \}', svc) is not None)
ok("with By hour on, the room opens on the theme showing", "inUse: Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme" in room and "stage.begin(room.inUse);" in room)
ok("By hour ends the trying first", "function toggleByHour() { root.putBack(); Appearance.set({ by_hour: !Appearance.choice.by_hour });" in svc
   and "Appearance.set({ by_hour" not in apv + room and "onFlipped: Themes.toggleByHour()" in apv)
# Greptile on #300: the list read again keeps the card the person moved
# to, by its key (ADR 0404: PickerStage).
ok("a list read again keeps the theme the person moved to", "keyOf: t => t.name" in room and "onChosenChanged: stage.chosenKey = stage.chosen ? stage.keyOf(stage.chosen) : \"\"" in stage
   and "if (stage.keyOf(stage.items[stage.order[p]]) === key) return p;" in stage and "pos = stage.posOf(stage.chosenKey);" in stage)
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
   all(re.search(r'^description = "[^"]+"$', rd("themes/" + f + "/theme.toml"), re.M) for f in os.listdir(os.path.join(root, "themes"))))
# ADR 0404: a card is the theme's preview, else its wallpaper, and its
# colours: a strip of base, surface, accent, turquoise, success, warning
# and danger, from its card, never the shell's.
ok("a card shows the theme's preview, else its wallpaper", "pictureOf: t => t.preview || t.wallpaper || \"\"" in room)
ok("a card's strip is its theme's seven colours, never the shell's", "return [c.base, c.surface, c.accent, c.turquoise, c.success, c.warning, c.danger].filter(x => !!x);" in room
   and "color: colours.length > 0 ? colours[0] : Theme.surface" in row and "Theme.base" not in row)
ok("a card's picture is decoded at the card's size, off the engine's cache, only near the chosen one",
   "sourceSize.width: row.cardWidth" in row and "cache: false" in row and "asynchronous: true" in row and "source: card.keepsPicture && path !== \"\" ? \"file://\" + path : \"\"" in row and "readonly property bool keepsPicture: row.visible ? (pos >= 0 ? nearAt(pos) : holding) : pos >= 0 && (d === 0 || (wantsGlimpse && !glimpse.current && picture.status !== Image.Null))" in row)
ok("the chosen card about half the screen, 16:10, the others smaller by distance", "const w = Math.round(Math.min(sw * 880 / 1920, sh * 550 / 1080 * 1.6));" in rd("shell/services/CardsLogic.js")
   and "const scales = [1, 0.56, 0.44, 0.36];" in rd("shell/services/CardsLogic.js") and "Cards.cardSize(stage.width, stage.height)" in stage)
# Saman (2027-01-01): nothing but the cards and the chosen one's name.
ok("nothing else on the screen: no header, words, key hints, accents or By hour",
   not re.search(r'text: "Themes"|description|Yours|In use|"Try on"|"Put back"|Toggle|accents|Appearance\.error', room + stage + row)
   and stage.count("Label {") == 1 and row.count("Label {") == 1)
ok("the letters typed show only while something is typed; no search field", "text: stage.typed visible: stage.typed !== \"\"" in stage and "TextInput" not in stage + row and "TextField" not in stage + row)
ok("the veil is the theme's base, the desktop seen through it", "color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.6 : 0.5)" in room)

# The look and the motion.
parts = room + stage + row
ok("the row turns by sliding each card: x, scale and opacity by animators",
   "XAnimator {" in row and "ScaleAnimator {" in row and "OpacityAnimator {" in row and "Behavior on x" not in row and "Behavior on width" not in row)
ok("motion is render-thread animators only",
   re.search(r'\b(NumberAnimation|PropertyAnimation|SmoothedAnimation|SpringAnimation|ColorAnimation)\b', parts) is None
   and "ScaleAnimator" in room and "OpacityAnimator" in room)
ok("no animator runs where it cannot land: reduced motion and a hidden row set at once",
   "const live = card.placed && row.visible && !Theme.reducedMotion;" in row and "enabled: !Theme.reducedMotion && row.visible" in row and "if (Theme.reducedMotion || !row.visible || glimpse.current) opacity = 1;" in row
   and "row.settle();" in stage)
ok("no blur and no script on a timer", re.search(r'MultiEffect|FastBlur|GaussianBlur|blurEnabled|ShaderEffect|Timer \{', parts) is None)
ok("square corners", re.search(r'\bradius:', parts) is None)
ok("the room's words name no other system", "Themes" in room)
ok("the room says when its first frame is on the screen (SIMURVAN_PERF only)", 'PerfProbe { name: "themes" armed: room.open }' in room)

# ADR 0252: your own themes are in the row like any other, with no line
# on how to start one (ADR 0389).
ok("no line on how to start a theme in the room", "simurvan theme new <name>" not in parts)
guide = rd("docs/THEMES.md")
ok("docs/THEMES.md shows how to make, check and send a theme",
   "simurvan theme new" in guide and "simurvan theme check" in guide and "~/.config/simurvan/themes" in guide
   and "themes/<name>/theme.toml" in guide and "[seed]" in guide and "BUILTIN" in guide and "THEMES" in guide)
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
ok("Appearance chooses the accent and By hour through Themes, never the theme itself", "component AccentSwatches" in apv and "Appearance.set({ by_hour" not in apv and "Appearance.set({ accent" not in apv and "Appearance.set({ theme" not in apv)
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

# CardsLogic.js under node (ADR 0404): which cards the letters keep, how
# far each is round the endless row, whether it slides, where it sits.
node - "$ROOT/shell/services/MenuText.js" "$ROOT/shell/services/CardsLogic.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
const strip = f => fs.readFileSync(f, "utf8").replace(/^\.pragma library\s*$/m, "").replace(/^\.import .*$/mg, "");
const ctx = {};
vm.createContext(ctx);
let C = null;
try {
    vm.runInContext(strip(process.argv[2]) + "\nthis.MenuText = { fold, score };", ctx);
    vm.runInContext(strip(process.argv[3]) + "\nthis.C = { filtered, positions, distance, step, slides, scaleAt, shadeAt, offset, onScreen, cardSize, farthest };", ctx);
    C = ctx.C;
} catch (e) { ok("CardsLogic.js loads: " + e, false); }
if (C) {
    const themes = [["Tokyo Night", "tokyo-night"], ["Ros\u00e9 Pine", "rose-pine"], ["Nord", "nord"], ["Gruvbox", "gruvbox"],
        ["Everforest", "everforest"], ["Catppuccin", "catppuccin"], ["Catppuccin Latte", "catppuccin-latte"]].map(([d, n]) => ({ display_name: d, name: n }));
    const w = t => [t.display_name, t.name];
    const names = o => o.map(i => themes[i].name).join(",");
    ok("nothing typed keeps every card, in order", names(C.filtered(themes, "", w)) === themes.map(t => t.name).join(","));
    ok("spaces alone are nothing typed", C.filtered(themes, "  ", w).length === themes.length);
    ok("letters together keep only the names that hold them (ro: Ros\u00e9 Pine)", names(C.filtered(themes, "ro", w)) === "rose-pine");
    ok("in any case, accents folded (ROSE: Ros\u00e9 Pine)", names(C.filtered(themes, "ROSE", w)) === "rose-pine");
    ok("a name's start first, then a word's start (cat: Catppuccin, Catppuccin Latte)", names(C.filtered(themes, "cat", w)) === "catppuccin,catppuccin-latte");
    ok("a word's start inside the name (latte: Catppuccin Latte)", names(C.filtered(themes, "latte", w)) === "catppuccin-latte");
    ok("the folder's name finds it too (tokyo-n)", names(C.filtered(themes, "tokyo-n", w)) === "tokyo-night");
    ok("letters in order only when no name holds them together (tkn: Tokyo Night)", names(C.filtered(themes, "tkn", w)) === "tokyo-night");
    ok("letters no name has keep none", C.filtered(themes, "zzz", w).length === 0);
    ok("a card with no names is passed over", C.filtered([{}, themes[2]], "nord", t => t.name ? [t.name] : []).join() === "1");
    const pos = C.positions(5, [3, 1]);
    ok("positions: where each card is in the order, -1 when dropped", pos.join() === "-1,1,-1,0,-1");
    ok("distance: the chosen card is 0", C.distance(2, 2, 7) === 0);
    ok("distance: after and before it, the short way round", C.distance(3, 2, 7) === 1 && C.distance(1, 2, 7) === -1 && C.distance(6, 0, 7) === -1 && C.distance(0, 6, 7) === 1);
    ok("distance: as many on each side as fit (7: three each)", [0, 1, 2, 3, 4, 5, 6].map(p => C.distance(p, 0, 7)).join() === "0,1,2,3,-3,-2,-1");
    ok("distance: an even row's one left over goes after", [0, 1, 2, 3].map(p => C.distance(p, 0, 4)).join() === "0,1,2,-1");
    ok("distance: a card dropped, or no cards, is 0", C.distance(-1, 0, 4) === 0 && C.distance(0, 0, 0) === 0);
    ok("step: the short way round", C.step(0, 6, 7) === -1 && C.step(6, 0, 7) === 1 && C.step(1, 3, 7) === 2);
    // A turn by one: every card moves one place the other way and slides,
    // but the one that comes round from the far end is put there at once.
    const before = [0, 1, 2, 3, 4, 5, 6].map(p => C.distance(p, 0, 7)), after = [0, 1, 2, 3, 4, 5, 6].map(p => C.distance(p, 1, 7));
    const slid = before.map((b, i) => C.slides(b, after[i], C.step(0, 1, 7)));
    ok("a turn slides every card but the one that came round", slid.filter(x => !x).length === 1 && !slid[4]);
    ok("a click two along slides them too", C.slides(2, 0, 2) && C.slides(0, -2, 2));
    ok("letters typed (no turn) slide nothing", !C.slides(1, 0, 0) && !C.slides(0, 0, 0));
    ok("sizes by distance: whole, 56%, 44%, 36%, and no smaller", [0, 1, -1, 2, 3, 5].map(C.scaleAt).join() === "1,0.56,0.56,0.44,0.36,0.36");
    ok("brightness by distance: whole, dimmer, none past the farthest drawn", C.shadeAt(0) === 1 && C.shadeAt(1) < 1 && C.shadeAt(2) < C.shadeAt(1) && C.shadeAt(3) < C.shadeAt(2) && C.shadeAt(4) === 0);
    const o1 = C.offset(1, 880, 26), o2 = C.offset(2, 880, 26);
    ok("places: equal gaps between the cards as drawn", Math.abs((o1 - 880 * 0.56 / 2) - (880 / 2) - 26) < 1e-9 && Math.abs((o2 - 880 * 0.44 / 2) - (o1 + 880 * 0.56 / 2) - 26) < 1e-9);
    ok("places: the same on each side", C.offset(-2, 880, 26) === -o2 && C.offset(0, 880, 26) === 0);
    const s1 = C.cardSize(1920, 1080), s2 = C.cardSize(3840, 2160), s3 = C.cardSize(3440, 1440), s4 = C.cardSize(1280, 1024);
    ok("the chosen card is 880 by 550 on 1920 by 1080", s1.w === 880 && s1.h === 550);
    ok("twice that on twice the screen", s2.w === 1760 && s2.h === 1100);
    ok("never taller than about half a wide screen", s3.h <= 1440 * 0.51 && Math.abs(s3.w / s3.h - 1.6) < 0.01);
    ok("and about half a narrow one's width", s4.w === Math.round(1280 * 880 / 1920));
    // ADR 0412: which cards a closed room keeps a copy of, those on the
    // screen when it opens: on a 16:9 screen the chosen one and one each
    // side; on a wide one, two each side.
    const seen = (sw, sh) => { const c = C.cardSize(sw, sh); return [-3, -2, -1, 0, 1, 2, 3].filter(d => C.onScreen(d, c.w, Math.round(c.w * 0.03), sw)).join(); };
    ok("on the screen at 1920 by 1080: the chosen card and one each side", seen(1920, 1080) === "-1,0,1");
    ok("the same at twice the size", seen(3840, 2160) === "-1,0,1");
    ok("two each side on a wide screen", seen(3440, 1440) === "-2,-1,0,1,2");
}
console.log(`cards logic: ${passed} passed, ${fails} failed`);
process.exit(fails ? 1 : 0);
JS
cards=$?
exit $(( py || js || cards ))
