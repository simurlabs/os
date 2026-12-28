#!/usr/bin/env bash
# The pickers and the menu's keys (ADR 0342), read from the files and
# from MenuText's functions run in node:
#  - Clipboard, Emoji and Symbols are pickers: SUPER+V and SUPER+. open
#    them alone, three tabs over the card, Tab and Shift+Tab between them;
#    found by the search they open alone too;
#  - the strip of tabs is Apps, Settings, Install, Power; Ctrl+1 to
#    Ctrl+4 choose one;
#  - Esc closes the whole menu from any place and page; Backspace goes
#    back one level, and only once the search is empty.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
command -v node >/dev/null || { echo "FAIL: needs node"; exit 1; }
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
root = sys.argv[1]
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)
def read(p):
    p = os.path.join(root, p)
    return open(p).read() if os.path.isfile(p) else ""

L = read("shell/launcher/Launcher.qml")
menutext = read("shell/services/MenuText.js")
menu = read("shell/services/Menu.qml")
shellq = read("shell/shell.qml")
emoji = read("shell/services/Emoji.qml")
sym = read("shell/launcher/symbols/SymbolsView.qml")
clip = read("shell/launcher/clipboard/ClipboardView.qml")
emv = read("shell/launcher/emoji/EmojiView.qml")
inst = read("shell/launcher/install/InstallView.qml")
kb = read("shell/launcher/keyboard/KeyboardView.qml")
dv = read("shell/launcher/defaults/DefaultsView.qml")
app = read("shell/launcher/appearance/AppearanceView.qml")
actions = json.load(open(os.path.join(root, "system/usr/share/simurvan/actions.json")))

js = r"""
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8");
const vm = require("vm");
const m = { console };
vm.createContext(m);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\n;globalThis.tabs = tabs;", m);
if (typeof m.nextPicker !== "function") m.nextPicker = null;
if (typeof m.tabOfDigit !== "function") m.tabOfDigit = null;
const out = {};
out.tabs = m.tabs.map(t => t.id);
out.next = m.nextPicker ? [m.nextPicker("clipboard", 1), m.nextPicker("symbols", 1), m.nextPicker("clipboard", -1), m.nextPicker("emoji", -1), m.nextPicker("appearance", 1)] : null;
out.digit = m.tabOfDigit ? [m.tabOfDigit(1, 4), m.tabOfDigit(4, 4), m.tabOfDigit(5, 4), m.tabOfDigit(0, 4)] : null;
const base = { page: false, types: false, erases: false, slider: false, ctrl: false, alt: false, rail: 0, tabs: 4, atStart: true };
out.esc = ["search", "body", "rail"].map(z => m.keyOwner(Object.assign({}, base, { name: "escape", zone: z })).owner);
out.escPage = m.keyOwner(Object.assign({}, base, { name: "escape", zone: "rail", page: true })).owner;
out.escSlider = m.keyOwner(Object.assign({}, base, { name: "escape", zone: "body", slider: true })).owner;
out.keys = m.keys.map(k => k.key.join("+") + "=" + k.title);
console.log(JSON.stringify(out));
"""
try:
    r = json.loads(subprocess.run(["node", "-e", js, os.path.join(root, "shell/services/MenuText.js")], capture_output=True, text=True, check=True).stdout)
except Exception as e:
    print("FAIL: MenuText did not run:", e)
    sys.exit(1)

ok("0342: the strip is Apps, Settings, Install, Power", r["tabs"] == ["apps", "settings", "install", "power"])
ok("0342: Tab goes to the next picker, round at the ends; not a picker, none", r["next"] == ["emoji", "clipboard", "symbols", "clipboard", ""])
ok("0342: Ctrl+1 to Ctrl+4 are the four tabs, nothing past them", r["digit"] == [0, 3, -1, -1])
ok("0342: Esc closes from the search, the rows and the strip", r["esc"] == ["close", "close", "close"])
ok("0342: Esc closes from the strip with a page open, and over the Sound slider", r["escPage"] == "close" and r["escSlider"] == "close")
ok("0342: the Keys panel says what Esc and Backspace do now", "Esc=Close the menu, from any page" in r["keys"] and "Backspace=Erase; with no words, back one level" in r["keys"] and "CTRL+1–4=A tab of the strip" in r["keys"] and "Tab=Pickers: the next picker" in r["keys"])

ok("0342: the menu's search no longer clears on Esc", "field.text = \"\";\n                        else if (!win.up())" not in L)
ok("0342: both of the menu's key paths close on Esc", L.count('who.owner === "close"') == 2)
ok("0342: the picker tabs show only alone, over the card", re.search(r"id: pickerTabs\s+visible: Ui\.menuAlone", L) is not None and '["symbols", "Symbols", "type"]' in L)
pk = read("shell/launcher/PickerKeys.qml")
ok("0342 review: alone, Tab and Shift+Tab are the window's shortcuts, before a search field can take them (keys driven in tests/pickers_keys_test.sh)", "PickerKeys {" in L and 'sequences: ["Tab", "Ctrl+Tab"]' in pk and '"Shift+Tab", "Backtab"' in pk and "context: Qt.WindowShortcut" in pk and "MenuText.nextPicker(Ui.menuPage, step)" in pk)
ok("0342: Ctrl+digit picks a tab in the menu and from a page, never alone", L.count("win.digitTab(") >= 2 and "if (Ui.menuAlone || key < Qt.Key_1" in L)
ok("0342: Symbols is a page of the card", "id: symbolsView" in L and 'Ui.menuPage === "symbols" ? symbolsView.item' in L)
ok("0342: a picker found by the search opens alone", "Ui.menuAlone = MenuText.pickers.indexOf(name) >= 0" in menu)
ok("0342: the IPC opens Symbols alone too", 'page === "clipboard" || page === "emoji" || page === "symbols"' in shellq)
a = {x["id"]: x for x in actions["actions"]}
ok("0342: Symbols is in the menu's search", a.get("menu:symbols", {}).get("do") == "shell:menu symbols")

ok("0342: a symbol is typed or copied as it is, not kept among emoji used", "function typeText(t)" in emoji and "function copyText(t)" in emoji and "root.use(" not in emoji.split("function typeText(t)")[1].split("function copy(it)")[0])
ok("0342: Symbols: Enter types, Shift+Enter copies, Esc closes, Backspace back", "Emoji.typeText(ch)" in sym and "Emoji.copyText(ch)" in sym and "root.pick(root.g, root.i, !!(event.modifiers & Qt.ShiftModifier))" in sym and "Ui.launcherOpen = false" in sym and "Qt.Key_Backspace" in sym)
ok("0342: Symbols' arrows move the way the row is drawn", "!== Ui.rightToLeft" in sym)
persian = re.findall(r'[\u0600-\u06FF]', sym)
ok("0342: Symbols' Persian marks are escapes in the file (ADR 0190)", persian == [])

for name, text in (("Clipboard", clip), ("Emoji", emv)):
    ok(f"0342: {name}: Esc closes (its question first), the search no longer clears on Esc", re.search(r"Key_Escape\) \{[^}]*?Ui\.launcherOpen = false;", text, re.S) is not None and 'else if (field.text !== "")\n                field.text = "";' not in text)
    ok(f"0342: {name}: Backspace in an empty search goes back", 'event.key === Qt.Key_Backspace && field.text === ""' in text)
ok("0342: Install: Esc closes, Backspace in an empty search goes back", "if (k === Qt.Key_Escape) {\n            Ui.launcherOpen = false;" in inst and 'fromField && k === Qt.Key_Backspace && field.text === ""' in inst)
ok("0342: Keyboard: Esc closes, Backspace closes the drawer then the page; Delete alone removes", "if (k === Qt.Key_Escape) {\n            Ui.launcherOpen = false;" in kb and "event.key === Qt.Key_Delete && many" in kb and "Qt.Key_Backspace) && many" not in kb)
ok("0342 review: Keyboard's language search keeps Backspace for its words", 'k === Qt.Key_Backspace && search.text === ""' in kb)
ok("0342: no page of the menu says Esc goes back; its foot hints are gone (Saman, ADR 0340)", '["Esc", "Back"]' not in kb + dv + app and "KeyHints" not in kb + dv + app)
ok("0342 review: Symbols' grid scrolls above its footer, the chosen row kept in sight", "objectName: \"symbolsFlick\"" in sym and "anchors.bottom: foot.top" in sym and "grid.forceLayout();" in sym and "onGChanged: root.reveal()" in sym and "onHeightChanged: root.reveal()" in sym and "onContentHeightChanged: root.reveal()" in sym and "Qt.callLater" not in sym)
ok("0342 review: each symbol is a choice a screen reader names and presses", "Accessible.role: Accessible.Button" in sym and "Accessible.name: cell.modelData[1]" in sym and "Accessible.onPressAction: root.pick(group.index, cell.index, false)" in sym)
ok("0342: Default apps: Esc closes, Backspace closes the drawer then the page", "if (k === Qt.Key_Escape) {\n            Ui.launcherOpen = false;" in dv and "} else if (k === Qt.Key_Backspace) {" in dv)
ok("0342: Appearance: Esc closes, Backspace back unless a field has words", "Keys.onEscapePressed: Ui.launcherOpen = false" in L and "event.key === Qt.Key_Backspace" in app and 'f.text !== ""' in app)

sys.exit(1 if fails else 0)
PY
