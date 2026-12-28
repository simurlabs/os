#!/usr/bin/env bash
# Touchpad, its own page of the menu (ADR 0344), as the files have it: the
# touchpad and mouse rows moved out of Keyboard into PointerView, named
# Touchpad (Mouse with no touchpad), opened from System's "Input";
# the page answers the keys as every page does; a switch says Enabled or
# Disabled with a tick when enabled, never Kept; a first row turns the
# touchpad itself on and off; the real touchpad icon; `simurvan pointer
# get` reads tap to click by the name the Lua config gives it.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def read(p): return open(os.path.join(root, p), encoding="utf-8").read()
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1; print("ok   " + name)
    else:
        failed += 1; print("FAIL " + name)

pv = read("shell/launcher/pointer/PointerView.qml")
kv = read("shell/launcher/keyboard/KeyboardView.qml")
L = read("shell/launcher/Launcher.qml")
sv = read("shell/launcher/system/SystemView.qml")
pr = read("shell/components/PanelRow.qml")
ar = read("shell/components/AppRow.qml")
rs = read("crates/simurvan-cli/src/pointer_panel.rs")

ok("the page is named Touchpad, or Mouse with no touchpad", 'title: Pointer.touchpad ? "Touchpad" : "Mouse"' in pv)
ok("the header is the back chevron and the name only", re.search(r"PageHeader \{[^}]*showBack: true[^}]*\}", pv, re.S) is not None and "subtitle" not in pv)
ok("no key hints at the foot", "KeyHints" not in pv)
for row in ["Touchpad", "Tap to click", "Natural scrolling", "Ignore while typing", "Mouse scrolls naturally", "Pointer speed"]:
    ok(f"the page has {row}", f'"{row}"' in pv)
ok("the page reads the pointer when it opens", "Pointer.refresh()" in pv)
ok("an error is said quietly", "text: Pointer.error" in pv and "color: Theme.muted" in pv)
ok("no Kept on this page", "Kept" not in pv and ".say(" not in pv)
ok("a switch says Enabled or Disabled", 'value: on ? "Enabled" : "Disabled"' in pv)
ok("Enabled in accent, Disabled muted", "valueColor: on ? Theme.accent : Theme.muted" in pv)
ok("an enabled switch wears a tick", "tick: on" in pv)
ok("the first row turns the touchpad on and off, only with a touchpad",
   re.search(r'id: padRow\s*visible: Pointer\.loaded && Pointer\.touchpad\s*icon: "touchpad"\s*title: "Touchpad"', pv) is not None
   and "on: Pointer.touchpadEnabled" in pv and "Pointer.setTouchpad(!Pointer.touchpadEnabled)" in pv)
ok("the first row takes the keys first", "[padRow, mouseRow]" in pv)
ok("the header and tile wear the touchpad icon, the mouse row the mouse",
   'icon: Pointer.touchpad ? "touchpad" : "mouse"' in sv and 'icon: "mouse"' in pv)
ok("the touchpad icon is drawn", '"touchpad":' in read("shell/components/Icons.js"))
ok("PanelRow can wear a tick for its state", "property bool tick: false" in pr)
svc = read("shell/services/Pointer.qml")
ok("the service reads and sets the touchpad", "root.touchpadEnabled = j.touchpad_enabled !== false" in svc
   and 'set("touchpad", on ? "on" : "off", "touchpad")' in svc)
ok("set takes --touchpad on|off", "touchpad: Option<bool>" in read("crates/simurvan-cli/src/main.rs"))
ok("Esc closes the whole menu, Backspace goes back, Up and Down move",
   "Ui.launcherOpen = false" in pv and "Qt.Key_Backspace)\n            root.back()" in pv and "move(true)" in pv and "move(false)" in pv)
ok("Keyboard keeps no pointer row", "Pointer." not in kv and "Tap to click" not in kv and "Touchpad and mouse" not in kv)
ok("the card loads the page on this screen, Back through closePage",
   'active: Ui.menuPage === "pointer" && win.onThisScreen' in L and re.search(r"PointerView \{\s*focus: true\s*onBack: win\.closePage\(\)", L) is not None)
ok("the page takes the keys like the others", 'Ui.menuPage === "pointer" ? pointerView.item' in L)
ok("System's Input has Keyboard, Touchpad, Shortcuts in order; Default apps is its own section after it",
   re.search(r'title: "Input",.*?"menu:keyboard".*?"page:pointer".*?"panel:keys".*?title: "Default apps"', sv, re.S) is not None)
ok("the tile is named as the page, with a live word only when real",
   'title: Pointer.touchpad ? "Touchpad" : "Mouse"' in sv and 'note: Pointer.loaded && Pointer.touchpad && Pointer.tapToClick ? "Tap to click" : ""' in sv)
ok("the search finds it by touchpad, mouse, pointer, tap, scroll, speed", 'words: "touchpad mouse pointer tap scroll speed"' in sv)
ok("System reads the pointer for the tile", "Pointer.refresh();" in sv)
for name, f in [("PanelRow", pr), ("AppRow", ar)]:
    ok(f"{name}: Kept is a green tick alone, the word still read out",
       'readonly property bool kept: said === "Kept"' in f and "root.kept ?" in f and 'name: "check"' in f
       and "color: Theme.success" in f and 'root.said !== "" ? root.said' in f)
ok("tap to click is read by the Lua name first, the dashed one after",
   'TAP_TO_CLICK: [&str; 2] = [\n    "input:touchpad:tap_to_click",\n    "input:touchpad:tap-to-click",\n]' in rs or
   '["input:touchpad:tap_to_click", "input:touchpad:tap-to-click"]' in rs)
ok("get reads tap to click through the fallback", "first_option(&TAP_TO_CLICK, option)" in rs and 'on("input:touchpad:tap-to-click"' not in rs)
tr = pv[pv.index("component ToggleRow"):]
ok("a switch has no side arrows: only Enter, Space or a click flips it (Saman 2026-12-27)", "steps: true" not in tr and "onStepped" not in tr and "onActivated: flip()" in tr)
ok("no number radius and no hard-coded colours", not re.search(r'^\s*radius: [0-9]', pv, re.M) and not re.search(r'"#[0-9a-fA-F]{3,8}"', pv))
import json, subprocess
acts = {a["id"]: a for a in json.loads(read("system/usr/share/simurvan/actions.json"))["actions"]}
mp = acts.get("menu:pointer", {})
ok("the menu has Touchpad, in Setup (review on #403)", mp.get("title") == "Touchpad" and mp.get("group") == "setup" and mp.get("icon") == "touchpad")
ok("Touchpad is found by the pointer words", all(w in mp.get("words", "").split() for w in ["touchpad", "mouse", "pointer", "scrolling", "tap", "speed"]))
ok("a menu: action opens its page, so menu:pointer opens the Touchpad page",
   'if (kind === "menu") {' in read("shell/services/Menu.qml") and 'Ui.menuPage = name;' in read("shell/services/Menu.qml") and 'Ui.menuPage === "pointer"' in L)
# The menu's own search over every action: the pointer words find
# Touchpad first, and never Keyboard.
js = r"""
const fs = require("fs"), vm = require("vm");
const [mt, acts] = process.argv.slice(1);
const ctx = {}; vm.createContext(ctx);
vm.runInContext(fs.readFileSync(mt, "utf8").replace(/^\.pragma library\s*$/m, ""), ctx);
const items = JSON.parse(fs.readFileSync(acts, "utf8")).actions.filter(a => a.group).map(a => ({ id: a.id, title: a.title, words: a.words || "" }));
const index = ctx.indexed(items, {});
const lang = { layouts: {}, latin: {}, mine: [], why: {} };
const out = {};
for (const w of ["touchpad", "mouse", "scrolling", "pointer"]) out[w] = ctx.rank(index, w, {}, 1e9, 5, lang).map(x => x.id);
console.log(JSON.stringify(out));
"""
try:
    got = json.loads(subprocess.run(["node", "-e", js, os.path.join(root, "shell/services/MenuText.js"), os.path.join(root, "system/usr/share/simurvan/actions.json")],
                                    capture_output=True, text=True, check=True).stdout)
except Exception as e:
    got = {}; print("node:", e)
for w in ["touchpad", "mouse", "scrolling", "pointer"]:
    r = got.get(w, [])
    ok(f"the menu's search for {w} finds Touchpad first, not Keyboard", r[:1] == ["menu:pointer"] and "menu:keyboard" not in r)
print(f"shell pointer: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
