#!/usr/bin/env bash
# The Shelf (ADR 0341), read from the files themselves:
#  - the switches and the capture tools live in one shelf, opened by its
#    mark in the bar and by SUPER+Comma, and no longer in a menu tab;
#  - the shelf's letters are each its own, and every item says what it is;
#  - opened by the pointer it closes once the pointer has left; opened by
#    the key it holds the keyboard; a tool closes it;
#  - the IPC's old `menu switches` and `menu tools` open the shelf;
#  - an item whose program is missing is not shown (recording without
#    wf-recorder, a colour without hyprpicker).
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)
def read(p):
    p = os.path.join(root, p)
    return open(p).read() if os.path.isfile(p) else ""

shelf = read("shell/bar/Shelf.qml")
bar = read("shell/bar/Bar.qml")
ui = read("shell/services/Ui.qml")
shellq = read("shell/shell.qml")
order = read("shell/services/BarOrder.js")
menutext = read("shell/services/MenuText.js")
toggles = read("shell/services/Toggles.qml")
actions = json.load(open(os.path.join(root, "system/usr/share/simurvan/actions.json")))

ok("0341: the shelf exists", shelf != "")
letters = re.findall(r'letter: "([A-Z])"', shelf)
ok("0341: the shelf holds the four switches and five tools", len(letters) == 9)
ok("0341: each item of the shelf has its own letter", len(set(letters)) == len(letters))
for want in ("Do not disturb", "Night light", "Keep awake", "Talk to the model", "Screenshot of an area", "Screenshot of the screen", "Record the screen"):
    ok(f"0341: the shelf has {want}", f'"{want}"' in shelf)
ok("0341: the shelf's voice item is marked coming, and does nothing", "soon: true" in shelf and "if (!it || it.soon)" in shelf)
ok("0341: a tool closes the shelf, a switch keeps it open", "if (!it.toggle)" in shelf and "root.done()" in shelf)
ok("0341: Left and Right go round at the ends", "% n" in shelf)
ok("0341: a missing program hides its item", "there: Toggles.canRecord" in shelf and "there: Toggles.canPick" in shelf and "root.items.filter(it => it.there)" in shelf)
ok("0341: one name bubble, over the one pointed at or chosen", len(re.findall(r"id: tip\n", shelf)) == 1 and "rep.itemAt(root.named)" in shelf)

ok("0341: the bar has the shelf's mark, before the switches", '"shelf", "dnd"' in order and "shelf: shelfKind" in bar and "id: shelfKind" in bar)
ok("0341: the mark opens the shelf after a short rest, never at a glance", re.search(r"id: shelfOpenLater\s+interval: 1[0-9]{2}", bar) is not None)
ok("0341: opened by the pointer, it closes once the pointer has left", "running: win.shelfHere && !Ui.shelfByKey && !win.shelfHot" in bar)
ok("0341: opened by the key, it holds the keyboard; its own layer, never a popup (a grab needs a click of ours)", "WlrLayershell.keyboardFocus: Ui.shelfByKey ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" in bar and "id: shelfWindow" in bar and "PopupWindow {\n        id: shelfWindow" not in bar)
ok("0341: the shelf is one surface among the others", "root.shelfOpen = false;" in ui.split("function closeRooms()")[1][:200] if "function closeRooms()" in ui else False)

a = {x["id"]: x for x in actions["actions"]}
s = a.get("shell:shelf", {})
ok("0341: SUPER+Comma opens the shelf", s.get("key") == ["SUPER", ","] and s.get("bind") == "comma" and s.get("do") == "shell:shelf")
binds = [x.get("bind") for x in actions["actions"] if x.get("bind")]
ok("0341: no other action takes SUPER+Comma", binds.count("comma") == 1)
ok("0341: the IPC has shelf()", "function shelf(): void" in shellq)
ok("0341: menu switches and menu tools open the shelf", 'if (page === "switches" || page === "tools")' in shellq)
ok("0341: the menu has no Switches tab", 'id: "switches", title: "Switches"' not in menutext)

ok("0341: the whole screen can be recorded", "function toggleRecord(whole)" in toggles and "wf-recorder -o" in toggles)
ok("0341: a colour is picked only when hyprpicker is there", "command -v hyprpicker" in toggles and "function pickColour()" in toggles)

sys.exit(1 if fails else 0)
PY
