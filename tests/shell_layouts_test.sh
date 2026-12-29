#!/usr/bin/env bash
# Window layouts (ADR 0370), as the files have them: the five names and
# their engines; the keys in the one list of actions (SUPER+Y, SUPER+SHIFT+Y,
# SUPER+[ and SUPER+]) bound to the Lua module, never a plugin; the
# settings layer with the screens' layouts and the bar's choice (default
# Always, one line to change); the switch, the Layouts page and the bar's
# glyph in the shell, on the menu's look (soft fill, no accent line, no key
# hints, the name alone as header, one light), with glyphs drawn by us;
# `simurvan layouts` in Rust; the record and the changelog.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1; print("ok   " + name)
    else:
        failed += 1; print("FAIL " + name)

mod = rd("system/usr/share/simurvan/hypr/layouts.lua")
top = rd("system/usr/share/simurvan/hypr/simurvan.lua")
keys = rd("system/usr/share/simurvan/hypr/keys.lua")
dialogs = rd("system/usr/share/simurvan/hypr/dialogs.lua")
try:
    acts = {a["id"]: a for a in json.loads(rd("system/usr/share/simurvan/actions.json"))["actions"]}
except (ValueError, KeyError):
    acts = {}
try:
    setting = json.loads(rd("shell/settings/layouts.json"))
except ValueError:
    setting = {}
view = rd("shell/launcher/layouts/LayoutsView.qml")
section = rd("shell/launcher/layouts/section.json")
svc = rd("shell/services/Layouts.qml")
switch = rd("shell/bar/LayoutSwitch.qml")
bar = rd("shell/bar/Bar.qml")
shell = rd("shell/shell.qml")
layers = rd("shell/services/Layers.qml")
launcher = rd("shell/launcher/Launcher.qml")
system = rd("shell/launcher/system/SystemView.qml")
icons = rd("shell/components/Icons.js")
rs = rd("crates/simurvan-cli/src/layouts.rs")
main = rd("crates/simurvan-cli/src/main.rs")
adr = rd("docs/adr/0370-window-layouts.md")

# Lua: the five, the engines of the Hyprland we ship, no plugin.
ok("five layouts with plain names, each on a built-in engine",
   re.search(r'M\.engines = \{ tile = "dwindle", main = "master", scroll = "scrolling", stack = "monocle", float = "dwindle" \}', mod) is not None)
ok("the order the switch steps through", 'M.names = { "tile", "main", "scroll", "stack", "float" }' in mod)
ok("no plugin, no hyprpm", "hyprpm" not in mod and "plugin" not in mod.lower().replace("no plugin", ""))
ok("the module is read on every load of the config, before the keys",
   'simurvan.layout = require("/usr/share/simurvan/hypr/layouts")' in top
   and top.find("simurvan.layout = require") < top.find("layers\").load_all()")
   and "simurvan.layout.load()" in top)
ok("the picks are kept in the state folder, the screens' layouts in a settings layer",
   "XDG_STATE_HOME" in mod and "/simurvan/layouts.json" in mod and "/usr/share/simurvan/shell/settings/layouts.json" in mod
   and '"/etc/simurvan/layouts.json"' in mod)
ok("Rust hands a pick to Lua with one function", "simurvan_layout_set = " in mod)
ok("the dialogs are one list, read by the module", 'dialogs.lua' in mod and "classes = {" in dialogs and "titles = {" in dialogs and "pip = {" in dialogs)

# The keys, in the one list.
want = {
    "window:layouts": (["SUPER", "Y"], "Y", "hl:layouts"),
    "window:layoutsback": (["SUPER", "SHIFT", "Y"], "SHIFT + Y", "hl:layoutsback"),
    "window:narrower": (["SUPER", "["], "bracketleft", "hl:narrower"),
    "window:wider": (["SUPER", "]"], "bracketright", "hl:wider"),
}
for i, (key, bind, do) in want.items():
    a = acts.get(i, {})
    ok(f"{i}: {'+'.join(key)} in the Keys panel's Window group", a.get("key") == key and a.get("bind") == bind and a.get("do") == do and a.get("keys") == "window")
for name, what in [("layouts", "next"), ("layoutsback", "back"), ("narrower", "narrower"), ("wider", "wider")]:
    ok(f"keys.lua: hl:{name} is the module's {what}", f'{name} = function() return simurvan.layout.keys("{what}") end' in keys)
m = acts.get("menu:layouts", {})
ok("the menu finds Layouts by layout, tiling, scroll, master and float",
   m.get("title") == "Layouts" and all(w in m.get("words", "") for w in ["layout", "tiling", "scroll", "master", "float", "monocle", "stack"]) and m.get("group") == "style")
ok("SUPER+ALT stays yours", not any("ALT" in a.get("bind", "") for i, a in acts.items() if i.startswith("window:")))
doc = rd("docs/KEYBINDINGS.md")
ok("KEYBINDINGS.md lists the four keys", all(s in doc for s in ["`SUPER+Y`", "`SUPER+SHIFT+Y`", "`SUPER+[`", "`SUPER+]`"]))

# The settings layer.
ok("settings: wide Scroll, tall Main, other Tile, one window centred, dialogs float",
   setting.get("wide") == "scroll" and setting.get("tall") == "main" and setting.get("other") == "tile"
   and setting.get("single") == "centred" and setting.get("dialogs") is True)
ok("settings: the bar's glyph Always by default", setting.get("bar") == "always")
ok("the bar's default is one line in one file", sum(1 for l in rd("shell/settings/layouts.json").splitlines() if '"bar"' in l) == 1
   and '|| "always"' not in svc and '"bar": "always"' not in rs)
ok("Layers reads the layouts section like bar and panels", "readonly property var layouts: layoutsSection.value" in layers)

# The service.
ok("the service reads the picks from the state file, watched (no polling)",
   "FileView" in svc and "watchChanges: true" in svc and "layouts.json" in svc and "Timer" not in svc.replace("// no Timer", ""))
ok("the service hears the switch from Hyprland's events", "onRawEvent" in svc and '"simurvan-layouts"' in svc)
ok("the service sets through simurvan layouts set and config", '"simurvan", "layouts", "set"' in svc and '"simurvan", "layouts", "config"' in svc)
ok("the service asks the module to choose, open and cancel", "simurvan.layout.choose(" in svc and "simurvan.layout.from_bar()" in svc and "simurvan.layout.close()" in svc)
ok("an error is said once", "property string error" in svc)

# The switch.
ok("the switch: five tiles, one light (soft fill), a saffron dot on the current",
   "Theme.cursorFill" in switch and "Repeater" in switch and "Layouts.names" in switch and "Theme.accent" in switch and "dot" in switch)
ok("the switch: no title, no key hints, no accent line",
   "KeyHints" not in switch and "PageHeader" not in switch and "border.color: Theme.accent" not in switch and "accentLine" not in switch)
ok("the switch is on the focused screen only and takes no keys", "onThisScreen" in switch and "WlrKeyboardFocus.None" in switch)
ok("a click outside closes it", "Layouts.cancel()" in switch)
ok("the shell makes it on every screen", "LayoutSwitch {}" in shell)

# The page.
ok("the page's header is the name alone", re.search(r'PageHeader \{[^}]*title: "Layouts"[^}]*\}', view, re.S) is not None and "subtitle" not in view)
ok("the page has no key hints", "KeyHints" not in view)
for row in ["Wide screens", "Tall screens", "Other screens", "Dialogs float", "One window on a wide screen", "Show on bar"]:
    ok(f"the page has {row}", f'"{row}"' in view)
ok("Show on bar: Always, Only when changed, Never", all(w in view for w in ['"Always"', '"Only when changed"', '"Never"']))
ok("one window: Centred or Full width", '"Centred"' in view and '"Full width"' in view)
ok("the page's cards light with the rows' soft glass (Feel), never an accent line or ring",
   "Feel {" in view and "border.color: Theme.accent" not in view and "Theme.cursorFill" in rd("shell/components/Feel.qml"))
ok("one light: a key hides the pointer's light, a pointer move takes it back (Feel)",
   "Ui.keysShown = true" in view and "selected: card.selected" in view and "Ui.pointerMoved" in rd("shell/components/Feel.qml"))
ok("Esc closes the menu, Backspace goes back", "Ui.launcherOpen = false" in view and "Qt.Key_Backspace" in view)
ok("no numeric radius in the QML", not re.search(r"radius:\s*[0-9]", view + switch + bar[bar.find("layoutGlyph"):bar.find("layoutGlyph") + 4000] if "layoutGlyph" in bar else view + switch))
ok("section.json names the page", '"entry": "LayoutsView.qml"' in section and '"name": "layouts"' in section)
ok("the card loads the page on this screen, Back through closePage",
   'active: Ui.menuPage === "layouts" && win.onThisScreen' in launcher and re.search(r"LayoutsView \{\s*focus: true\s*onBack: win\.closePage\(\)", launcher) is not None)
ok("the page takes the keys like the others", 'Ui.menuPage === "layouts" ? layoutsView.item' in launcher)
ok("System's Look has a Layouts tile with the workspace's layout as its word",
   re.search(r'title: "Look",.*?id: "page:layouts",\s*title: "Layouts",.*?note: Layouts\.title\(Layouts\.current\)', system, re.S) is not None)

# The bar's glyph.
ok("the bar's glyph sits after the workspace numbers, muted", "id: layoutGlyph" in bar and "Theme.muted" in bar[bar.find("id: layoutGlyph"):bar.find("id: layoutGlyph") + 4000])
ok("the glyph follows Show on bar, for its own screen", "Layouts.showsOn(mon, layout)" in bar and 'root.barShow === "never"' in svc)
ok("clicking it opens the switch", "Layouts.openFromBar(layoutGlyph.wsId)" in bar)

# Review on #429 (CodeRabbit, Greptile).
ok("the glyph opens the switch for its own screen's workspace, by pointer and by screen reader",
   bar.count("Layouts.openFromBar(layoutGlyph.wsId)") == 2 and r'simurvan.layout.from_bar(\"" + id + "\")' in svc)
ok("what the pointer lights on the switch, Lua is told, so letting go applies it",
   "Layouts.light(tile.modelData)" in switch and r'simurvan.layout.light(\"" + n + "\")' in svc)
ok("a screen reader can choose a layout on the page",
   "Accessible.onPressAction: Layouts.set(card.modelData)" in view and "Accessible.onToggleAction: Layouts.set(card.modelData)" in view)
ok("a choice or setting made while one is being written waits and is written next, never dropped",
   "root.waitingSet" in svc and "root.waitingConfig" in svc and "if (setter.running)" in svc and "if (configer.running)" in svc)
hov = switch[switch.find("onHoveredChanged"):switch.find("onHoveredChanged") + 400]
ok("a still pointer under the switch never takes the keys' choice: Lua is told only after a real pointer move (Greptile on #429)",
   "Layouts.light" not in hov and re.search(r"onPointChanged: \{[^}]*Ui\.pointerMoved\([^}]*if \(!Ui\.keysShown[^}]*Layouts\.light\(tile\.modelData\)", switch, re.S) is not None)
cli = rd("docs/CLI.md")
ok("CLI.md says config's exits: 1 for a file that is not valid, 3 for one it cannot read",
   "simurvan layouts config" in cli and "exit 3" in cli[cli.find("simurvan layouts config"):cli.find("simurvan layouts config") + 900])

# Glyphs drawn by us.
for n in ["tile", "main", "scroll", "stack", "float"]:
    ok(f"the {n} glyph is drawn by us", re.search(r'"layout-' + n + r'": "M[^"]+"', icons) is not None)
ok("Icons.js says the layout glyphs are ours", "drawn by Simurvan" in icons and "ADR 0370" in icons)

# Rust.
ok("simurvan layouts get, set, adopt and config", all(f"LayoutsCmd::{c}" in main for c in ["Get", "Set", "Adopt", "Config"]))
ok("set takes a lock, applies, reads back and reverts", all(w in rs for w in ["lock(", "simurvan_layout_set", "tiledLayout", "revert"]))
ok("a pick it does not know is Tile", "A name it does not know is Tile" in rs and "Layout::Tile" in rs)

# Record and changelog.
ok("ADR 0370 is written and listed", adr.startswith("# ADR 0370") and "0370-window-layouts.md" in rd("docs/adr/README.md"))
cl = rd("CHANGELOG.md")
unrel = cl[cl.find("## [Unreleased]"):]
unrel = unrel[:unrel.find("\n## [", 5)] if "\n## [" in unrel[5:] else unrel
ok("CHANGELOG says it under Unreleased", "ADR 0370" in unrel)

print(f"shell layouts: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
