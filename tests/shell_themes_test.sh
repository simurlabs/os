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
ok("a theme is rendered for the shell once and kept", '["simurvan", "theme", "render", "quickshell", "--theme", name, "--chosen"]' in svc and "w[renderer.name] = d;" in svc and "const d = root.worn[name];" in svc)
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
ok("the themes come from `simurvan theme list --json`", '["simurvan", "theme", "list", "--json"]' in svc and "fn theme_list_json()" in main)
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

# Greptile on #301: an own theme edited since it was tried is rendered
# again, never shown in its old colours.
ok("an own theme's cached colours are dropped when the list is read again", re.search(r'for \(const t of l\) \{ if \(\(t\.own \|\| was\[t\.name\]\) && w\[t\.name\] !== undefined\) \{ delete w\[t\.name\];', svc) is not None)
# CodeRabbit on #414: a name now stands for one's own theme or the
# built-in behind it, so a cached render is dropped when the theme under the
# name was or is one's own, or the name is gone from the list.
ok("a cached render is dropped when the theme under its name changes", "const was = {};" in svc
   and "for (const t of root.list) was[t.name] = t.own === true;" in svc
   and re.search(r'for \(const t of l\) \{ if \(\(t\.own \|\| was\[t\.name\]\) && w\[t\.name\] !== undefined\)', svc) is not None
   and re.search(r'for \(const n of Object\.keys\(w\)\) \{ if \(!l\.some\(t => t\.name === n\)\)', svc) is not None)

# Appearance.
ok("Appearance no longer chooses the theme, the accent or By hour", "component Swatch" not in apv and "Appearance.set({ by_hour" not in apv and "Appearance.set({ accent" not in apv)
ok("Appearance opens the Themes room", "onClicked: Ui.themes()" in apv)

print(f"shell themes: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
