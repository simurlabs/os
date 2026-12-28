#!/usr/bin/env bash
# The keyboard settings, and the touchpad and mouse (ADR 0205; in the menu's
# Keyboard since ADR 0227, their own page since ADR 0344), read from the files:
#  - the answer first: the layout typing now, large, and the key that
#    switches;
#  - layouts as plain rows: Alt+Up/Down moves one, Delete twice removes it;
#  - the switch, repeat and wait step with Left and Right;
#  - touchpad rows only when there is a touchpad; tap to click, natural
#    scrolling, ignore while typing, the mouse wheel and speed, through
#    `simurvan pointer`, which keeps its own block in input.lua.
# ADR 0227: the bar's panel is only the answer (the layout typing, the key
# that switches, the layouts as chips; one layout: "Add a layout"); the
# settings live in the menu (Setup, Keyboard), first Typing with the list of
# languages and their layouts. The pure part, shell/services/
# KeyboardLogic.js, runs with node.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p)).read()
    except OSError:
        return ""
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

# changed (ADR 0227): the settings moved from the bar's panel to the menu.
page = rd("shell/launcher/keyboard/KeyboardView.qml")
bar = rd("shell/panels/keyboard/KeyboardPage.qml")
ptr = rd("shell/services/Pointer.qml")
rs = rd("crates/simurvan-cli/src/pointer_panel.rs")
cli = rd("crates/simurvan-cli/src/main.rs")

# changed (ADR 0227): the bar's panel answers in large type; a change made
# in the menu's Keyboard is said on its Typing row.
ok("the layout typing now comes first, large", "id: summary" in bar and "Keyboard.titleOf(Keyboard.current)" in bar and "26 * Appearance.textScale" in bar)
ok("a change is said on the Typing row", "typingRow.say(root.pending)" in page)
ok("layouts are plain rows that answer (Feel)", "component LayoutRow" in page and re.search(r"Feel \{\s*selected: row\.selected\s*armed: row\.armed", page) is not None)
ok("Delete removes a layout only on a second press", "Delete again to remove" in page and re.search(r"row\.armed = true;\s*disarm\.restart\(\);", page) is not None)
ok("Alt+Up and Alt+Down move a layout", "Qt.AltModifier" in page and "Keyboard.move(row.place, by)" in page)
ok("the switch, repeat and wait step with Left and Right", all(f"id: {r}" in page for r in ["switchRow", "rateRow", "delayRow"]) and page.count("steps: true") >= 3)
ok("held keys are kept once the steps stop", "repeatLater.restart()" in page and "Keyboard.setRepeat(root.rate, root.delay)" in page)
# changed (ADR 0227): the add field is the list of languages; Up and Down
# choose a language there, and move on through the rows elsewhere.
ok("Up and Down move through the rows outside the list", "move(true)" in page and "move(false)" in page and "function holds(item)" in page)
# changed (ADR 0344): the touchpad and mouse are their own page, PointerView.
pv = rd("shell/launcher/pointer/PointerView.qml")
ok("ADR 0344: Keyboard keeps no pointer row", "Pointer." not in page and "Touchpad and mouse" not in page)
ok("touchpad rows (the touchpad itself and three settings) show only with a touchpad", pv.count("Pointer.loaded && Pointer.touchpad") == 4)
for what, call in [("tap to click", "Pointer.setTap("), ("natural scrolling", "Pointer.setNatural("),
                   ("ignore while typing", "Pointer.setWhileTyping("), ("the mouse wheel", "Pointer.setMouseNatural("),
                   ("speed", "Pointer.setSpeed(")]:
    ok(f"the page changes {what}", call in pv)
ok("Enter puts the speed back to normal", "onActivated: Pointer.setSpeed(0)" in pv)
ok("the service goes through simurvan pointer", '["simurvan", "pointer", "set"' in ptr and '["simurvan", "pointer", "get"]' in ptr)
ok("speed waits until the steps stop", "speedLater.restart()" in ptr)
ok("the CLI has pointer get and set", "Pointer(PointerCmd)" in cli and "pointer_panel::set(" in cli and "pointer_panel::get()" in cli)
ok("the pointer keeps its own block in input.lua", "Pointer panel (written by the panel; change it there) begin" in rs and "merge_block(&file, BEGIN, END, &line)" in rs)
ok("a touchpad is found by its name", 'contains("touchpad")' in rs and 'contains("trackpad")' in rs)
ok("no hard-coded colours", not re.search(r'"#[0-9a-fA-F]{3,8}"', page + pv + ptr + bar))

# ADR 0227: the bar's panel is only the answer; the settings live in the menu.
kb = rd("shell/services/Keyboard.qml")
kl = rd("shell/services/KeyboardLogic.js")
ui = rd("shell/services/Ui.qml")
la = rd("shell/launcher/Launcher.qml")
import json
try:
    acts = {a["id"]: a for a in json.loads(rd("system/usr/share/simurvan/actions.json"))["actions"]}
except (ValueError, KeyError):
    acts = {}
ok("ADR 0227: KeyboardLogic.js holds the pure part", kl != "" and ".pragma library" in kl and "KeyboardLogic.languages(catalogue, q, layouts, shorts)" in kb)
ok("ADR 0227: the bar's panel holds only the answer (no rows, field, repeat, wait or pointer)",
   bar != "" and all(w not in bar for w in ["LayoutRow", "Field {", "setRepeat", "setSwitch", "Pointer.", "rateRow", "delayRow", "detail:", "SectionTitle"]))
ok("ADR 0227: the line under the name says the key that switches",
   "KeyboardLogic.switchLine(count, Keyboard.switchLabel)" in bar and "KeyboardLogic.switchLabel(switchKey, catalogue.switches)" in kb)
ok("ADR 0227: the layouts are chips, the one typing filled",
   re.search(r"Repeater \{\s*model: Keyboard\.layouts", bar) is not None and "index === Keyboard.active" in bar and "on ? Theme.accent : cursor && Ui.keysShown ? Qt.tint(Theme.raised, Theme.cursorFill)" in bar)
ok("ADR 0227: Left and Right move between chips, Enter or a click types with one",
   "Qt.Key_Left || k === Qt.Key_H" in bar and "Qt.Key_Return || k === Qt.Key_Enter" in bar and "Keyboard.use(i)" in bar and "root.pick(chip.index)" in bar)
ok("ADR 0227: Keyboard.use types with a layout now, through hyprctl",
   '["hyprctl", "switchxkblayout", "all", String(i)]' in kb and "function use(i)" in kb)
ok("ADR 0227: one layout: one quiet way to add one, opening the list of languages",
   "visible: root.count === 1" in bar and "Ui.keyboardSettings(true)" in bar and "Add a layout" in bar
   and 'root.menuPage = "keyboard"' in ui and "root.keyboardTyping = typing === true" in ui)
ok("ADR 0227: the add chip draws a 22 px line icon, stroke 2", re.search(r'name: "plus"\s*size: 22\s*weight: 2', bar) is not None)
mk = acts.get("menu:keyboard", {})
pk = acts.get("panel:keyboard", {})
ok("ADR 0227: Setup, Keyboard opens the settings in the menu", mk.get("group") == "setup" and mk.get("title") == "Keyboard" and mk.get("icon") == "languages")
ok("ADR 0227: the menu finds it by keyboard, layout, typing, Persian",
   all(w in (mk.get("title", "") + " " + mk.get("words", "")).lower().split() for w in ["keyboard", "layout", "typing", "persian", "farsi", "repeat"]))
ok("ADR 0344: the pointer words left Keyboard for Touchpad (review on #403)",
   not any(w in mk.get("words", "").lower().split() for w in ["touchpad", "mouse", "pointer", "scrolling", "tap", "speed"]))
ok("ADR 0227: the bar's panel keeps its key and leaves the menu's groups",
   pk.get("key") == ["SUPER", "CTRL", "K"] and pk.get("do") == "shell:toggle keyboard" and "group" not in pk)
ok("ADR 0227: the menu builds the page only while open, in its own card",
   re.search(r'Loader \{[^}]*active: Ui\.menuPage === "keyboard"', la, re.S) is not None and "sourceComponent: KeyboardView {" in la)
ok("ADR 0227: the menu shows the layout typing beside the entry", 'case "menu:keyboard":\n            return Keyboard.currentShort;' in la)
ok("ADR 0227: the menu keeps the keys of a page it opens on", 'if (Ui.menuPage === "")\n                field.input.forceActiveFocus();' in la)
ok("ADR 0227: Typing comes first, the layout typing as its value; Enter opens the languages",
   page.find('title: "Typing"') > 0 and page.find('title: "Typing"') < page.find("id: layoutRows")
   and "property Item first" not in page and "onActivated: root.drawer === \"\" ? root.openTyping() : root.closeTyping()" in page)
ok("ADR 0227: the list is searched, each language with its layouts as chips",
   "Keyboard.languages(search.text)" in page and "model: lang.open ? lang.modelData.layouts : []" in page and "forwardKeys: [langs]" in page)
ok("ADR 0227: Up/Down choose a language, Left/Right its layout, Enter adds, Esc closes the list",
   "KeyboardLogic.step(langs.cur" in page and "onAccepted: root.addAt(langs.picked, langs.cur)" in page and "Keyboard.add(l)" in page and "root.closeTyping();" in page)
ok("ADR 0227: layouts already added are marked, never added twice",
   "visible: chip.modelData.added" in page and 'name: "check"' in page and "if (l.added) {" in page and '"Added"' in page)
ok("ADR 0227 (0344: the pointer rows left): one drawer at a time: the rows below rest while the list is open",
   page.count('visible: root.drawer === ""') >= 5 and 'visible: root.drawer === "typing"' in page)
ok("ADR 0227: the bar's Add a layout opens the menu on the list", "if (Ui.keyboardTyping) {" in page and "root.openTyping();" in page)
ok("ADR 0227: this record exists", os.path.isfile(os.path.join(root, "docs/adr/0227-keyboard-answers-settings-in-the-menu.md")))

# The pure part, run with node on the system's own list (a small copy).
JS = r"""
const fs = require("fs"), vm = require("vm");
const out = {};
let src = "";
try { src = fs.readFileSync(process.argv[1], "utf8"); } catch (e) { console.log("{}"); process.exit(0); }
const c = {};
vm.createContext(c);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), c);
const t = (k, f) => { try { out[k] = f(); } catch (e) { out[k] = "error: " + e.message; } };
const L = (layout, variant, title) => ({ layout, variant, title });
const cat = { layouts: [
  L("us", "", "English (US)"), L("ir", "", "Persian"), L("de", "", "German"), L("gb", "", "English (UK)"),
  L("custom", "", "A user-defined custom Layout"), L("af", "", "Dari"),
  L("us", "colemak", "English (Colemak)"), L("us", "euro", "English (US, euro on 5)"), L("us", "chr", "English (US): Cherokee"),
  L("ir", "pes_phonetic", "Persian (phonetic)"), L("ir", "pes_keypad", "Persian (with Persian keypad)"), L("ir", "azb", "Azerbaijani (Iran)"),
  L("de", "azerty", "German: AZERTY"), L("gb", "dvorak", "English (UK, Dvorak)"), L("af", "fa-olpc", "Dari (Afghanistan, OLPC)")
], switches: [{ option: "grp:menu_toggle", title: "Menu" }] };
const mine = [L("us", ""), L("ir", "")];
const shorts = { us: "EN", gb: "EN", ir: "FA", af: "FA", de: "DE" };
const sum = q => c.languages(cat, q, mine, shorts).map(g => g.title + "[" + g.layouts.map(x => x.label + (x.added ? "*" : "")).join("|") + "]");
t("empty", () => sum(""));
t("persian", () => sum("persian"));
t("fa", () => sum("fa")[0]);
t("farsi", () => sum("farsi"));
t("ir", () => sum("ir")[0]);
t("dvorak", () => sum("dvorak"));
t("none", () => sum("zzz"));
t("labels", () => [c.chipLabel("Persian", "Persian"), c.chipLabel("Persian (phonetic)", "Persian"), c.chipLabel("German: AZERTY", "German"),
  c.chipLabel("English (UK, Dvorak)", "English (UK)"), c.chipLabel("English (Colemak)", "English (US)"), c.chipLabel("Azerbaijani (Iran)", "Persian")]);
t("switch", () => [c.switchLabel("grp:alt_shift_toggle", []), c.switchLabel("grp:menu_toggle", cat.switches), c.switchLabel("", []),
  c.switches("grp:menu_toggle", cat.switches).length, c.switches("grp:toggle", []).length]);
t("line", () => [c.switchLine(2, "Alt+Shift"), c.switchLine(1, "Alt+Shift"), c.switchLine(3, "")]);
t("first", () => [c.firstFree(c.languages(cat, "persian", mine, shorts)[0]), c.firstFree(c.languages(cat, "german", mine, shorts)[0]), c.firstFree(undefined)]);
t("step", () => [c.step(0, -1, 3), c.step(2, 1, 3), c.step(1, 1, 3), c.step(5, 1, 0)]);
t("added", () => [c.added(mine, L("ir", "")), c.added(mine, L("ir", "pes_keypad")), c.added([], L("us", ""))]);
console.log(JSON.stringify(out));
"""
import subprocess
try:
    r = subprocess.run(["node", "-e", JS, os.path.join(root, "shell/services/KeyboardLogic.js")], capture_output=True, text=True, timeout=30)
    J = json.loads(r.stdout.strip() or "{}")
except (OSError, ValueError, subprocess.TimeoutExpired):
    J = {}
g = J.get
ok("ADR 0227: nothing typed: your languages first, then A to Z; no custom placeholder",
   g("empty") == ["English (US)[Standard*|Cherokee|Colemak|euro on 5]", "Persian[Standard*|phonetic|with Persian keypad|Azerbaijani (Iran)]",
                  "Dari[Standard|Afghanistan, OLPC]", "English (UK)[Standard|Dvorak]", "German[Standard|AZERTY]"])
ok("ADR 0227: Persian is found by its name, its code, fa and Farsi",
   g("persian") == ["Persian[Standard*|phonetic|with Persian keypad|Azerbaijani (Iran)]"] and g("fa") == g("persian")[0]
   and g("farsi") == g("persian") and g("ir") == g("persian")[0])
ok("ADR 0227: a variant's name finds its language with only the layouts it names", g("dvorak") == ["English (UK)[Dvorak]"] and g("none") == [])
ok("ADR 0227: a chip says the variant's own words", g("labels") == ["Standard", "phonetic", "AZERTY", "Dvorak", "Colemak", "Azerbaijani (Iran)"])
ok("ADR 0227: the switch in words, another one the system has kept as a choice", g("switch") == ["Alt+Shift", "Menu", "", 5, 4])
ok("ADR 0227: the line names the switch only with two layouts or more", g("line") == ["Alt+Shift switches", "", ""])
ok("ADR 0227: the chip cursor starts on the first layout not added; steps stay inside",
   g("first") == [1, 0, 0] and g("step") == [0, 2, 2, 0] and g("added") == [True, False, False])

print(f"shell keyboard: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
