#!/usr/bin/env bash
# The Display panel (ADR 0203), read from the files:
#  - the answer first: the chosen screen's size, large, and its screen,
#    rate, scale and rotation under it;
#  - the screens side by side only when there are two or more;
#  - brightness, night light, then resolution, refresh rate, scale and
#    rotation, each stepping with Left and Right, a change in the accent;
#  - a change is tried for 15 s: Enter keeps, Esc puts back, Backspace
#    undoes the choice before it is tried;
#  - rotation reaches `simurvan monitors try --transform`, and a rule
#    keeps a turned screen turned.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, sys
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

page = rd("shell/panels/pages/DisplayPage.qml")
mp = rd("crates/simurvan-cli/src/monitor_panel.rs")
cli = rd("crates/simurvan-cli/src/main.rs")

ok("the old embedded page is gone", not os.path.exists(os.path.join(root, "shell/panels/pages/MonitorPage.qml")))
# changed (ADR 0214): the screen's name is the large line; size, rate,
# text size and space under it, or what a change waiting will change
ok("the screen's name is the large line", "text: Display.screenTitle(root.cur)" in page and "22 * Appearance.textScale" in page)
ok("size, rate, text size and space under it", "Display.summary(root.cur.width, root.cur.height, root.cur.refresh, root.cur.scale" in page)
ok("ADR 0214: a change waiting says what will change", "Display.changeLine(" in page and '". Enter tries it."' in page)
ok("the map shows only for two screens or more", "visible: root.screens.length > 1" in page)
ok("brightness keeps a floor", "Math.max(5, v)" in page)
ok("night light is a row that says what it did", 'title: "Night light"' in page and 'say(on ? "On" : "Off")' in page)
for row in ["sizeRow", "rateRow", "scaleRow", "turnRow"]:
    ok(row + " steps", "id: " + row in page)
# changed (ADR 0214): rotation names are short chips, scale is Text size
disp = rd("shell/services/Display.js")
ok("rotation has four plain names", '"Normal", "Right", "Upside down", "Left"' in disp and "Display.turnShort(t)" in page)
ok("text size says the space it leaves", 'title: "Text size"' in page and '"space of " + root.workspace(root.mode, root.step)' in page)
ok("ADR 0214: every choice shows as a chip", "component ChoiceRow" in page and page.count("ChoiceRow {") == 4 and "options: root.sizes.map" in page and "options: root.rates.map" in page and "options: root.scales.map" in page)
ok("ADR 0214: the chip in use has the accent edge, the chosen one is filled", "border.color: isInUse ? Theme.accent" in page and "Theme.accentSoft" in page)
ok("ADR 0214: Left and Right move the choice, Enter tries it", "cr.picked(cr.options[i][0])" in page and "root.apply(); event.accepted = true;" in page)
ok("ADR 0214: the refresh rate says how it feels", "Display.rateWord(root.mode.refresh)" in page and '"smooth"' in disp)
ok("ADR 0214: night light is a switch", 'label: "Night light"' in page and "on: Status.nightLight" in page)
ok("ADR 0214: the map shows each screen's size and rate", "parent.parent.modelData.width + \" × \"" in page)
ok("a change shows in the accent", page.count("? Theme.accent :") >= 5)
ok("A tries, Enter keeps, Esc puts back, Backspace undoes", "Qt.Key_A" in page and "keep()" in page and "revert()" in page and "Qt.Key_Backspace" in page)
ok("the try carries the rotation", '"--transform", String(root.turn)' in page)
ok("the CLI takes --transform", "transform: Option<u8>" in cli and "transform," in cli)
ok("a rule keeps a turned screen turned", "pub fn turned(" in mp and "screen.transform" in mp and "pub transform: u8" in mp)
ok("no screens is said plainly", "No screen answered." in page)

print(f"shell display: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
