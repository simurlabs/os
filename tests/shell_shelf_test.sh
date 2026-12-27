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
ok("0341: the shelf's voice item is marked coming, and does nothing", "soon: true" in shelf and "if (!d || d.soon)" in shelf)
ok("0341: a switch keeps the shelf open", "if (d.toggle || root.isLive(d.id))" in shelf)
ok("0341 review: a tool starts only once the shelf has left the screen (no shelf in a capture)", re.search(r"root\.pending = d\.id;\s+root\.done\(\);\s+afterClose\.restart\(\);", shelf) is not None and re.search(r"id: afterClose\s+interval: 2[0-9]{2}", shelf) is not None)
ok("0341: Left and Right go round at the ends", "% n" in shelf)
ok("0341: a missing program hides its item", "return Toggles.canRecord || Toggles.recording;" in shelf and "return Toggles.canPick;" in shelf and "root.defs.filter(d => root.there(d.id))" in shelf)
ok("0341 review: the row's items are fixed, a flip or a tick redraws no icon", "readonly property var defs:" in shelf and not re.search(r"defs:[^\]]*(Status|Toggles)\.", shelf, re.S))
ok("0341 review: one name bubble, placed by the index, never by an item the row may have remade", len(re.findall(r"id: tip\n", shelf)) == 1 and "root.faceMiddle(" in shelf and "itemAt(" not in shelf)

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
ok("0341 review: menu switches and menu tools open the shelf, never close it", re.search(r'if \(page === "switches" \|\| page === "tools"\) \{\s+Ui\.openShelf\(Ui\.screenInUse\(\), true\);', shellq) is not None)
ok("0341 review: a key opens it on exactly one screen", "function screenInUse()" in ui and "all[0].name" in ui and "Ui.toggleShelf(Ui.screenInUse())" in shellq and "readonly property bool shelfHere: Ui.shelfOpen && Ui.shelfScreen === win.screenName\n" in bar)
ok("0341 review: the rooms close before the shelf opens, and the shelf before a room", "root.closeRooms();" in ui.split("function openShelf(")[1][:400] and "root.closeShelf();" in ui.split("function themes()")[1][:120] and "root.closeShelf();" in ui.split("function fingerprint(on)")[1][:160])
ok("0341 review: the shelf is a layer above its click-away layer, whichever maps first", re.search(r'namespace: "simurvan-shelf"\n(?:\s*//.*\n)*\s*WlrLayershell\.layer: WlrLayer\.Overlay', bar) is not None and re.search(r'namespace: "simurvan-shelf-away"\n\s*WlrLayershell\.layer: WlrLayer\.Top', bar) is not None)
ok("0341 review: opened by the key, a click anywhere else, on any screen, closes it", "id: shelfAway" in bar and "visible: Ui.shelfOpen && Ui.shelfByKey" in bar and "visible: win.shelfHere && Ui.shelfByKey" not in bar and "onPressed: Ui.closeShelf()" in bar)
ok("0341 review: closed by a click on the mark, it waits for the pointer to leave", "win.shelfHeld = true;" in bar and "onMarkHoveredChanged: if (!win.markHovered) win.shelfHeld = false" in bar and "!win.shelfHeld" in bar)
ok("0341 review: H in bar mode opens it with the keyboard", "function keyActivate()" in bar and "Ui.openShelf(win.screenName, true);" in bar and "if (c.keyActivate !== undefined) c.keyActivate();" in bar)
ok("0341 review: SUPER+Comma over a shelf opened by the pointer shows the ring at once", "function onShelfByKeyChanged()" in bar and "shelf.keysShown = true;" in bar)
ok("0341: the menu has no Switches tab", 'id: "switches", title: "Switches"' not in menutext)

ok("0341 review: the whole screen recorded is the shelf's own, carried and checked, never looked up later", "function toggleRecord(output)" in toggles and 'wf-recorder -o "$2"' in toggles and "Quickshell.screens.some(s => s.name === output)" in toggles and "hyprctl" not in toggles.split("function toggleRecord")[1][:900] and "Toggles.toggleRecord(root.screenName)" in shelf)
ok("0341: a colour is picked only when hyprpicker is there", "command -v hyprpicker" in toggles and "function pickColour()" in toggles)
programs = read("packaging/programs.tsv")
baseline = read("crates/simurvan-system/src/baseline.rs")
ok("0341 review: hyprpicker is on the medium (ADR 0324)", "hyprpicker\thyprpicker\thyprpicker" in programs and '"hyprpicker",' in baseline)

sys.exit(1 if fails else 0)
PY
