#!/usr/bin/env bash
# The Keyboard panel with the touchpad and mouse (ADR 0205), read from the
# files:
#  - the answer first: the layout typing now, large, and the key that
#    switches;
#  - layouts as plain rows: Alt+Up/Down moves one, Delete twice removes it;
#  - the switch, repeat and wait step with Left and Right;
#  - touchpad rows only when there is a touchpad; tap to click, natural
#    scrolling, ignore while typing, the mouse wheel and speed, through
#    `simurvan pointer`, which keeps its own block in input.lua.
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

page = rd("shell/panels/pages/KeyboardPage.qml")
ptr = rd("shell/services/Pointer.qml")
rs = rd("crates/simurvan-cli/src/pointer_panel.rs")
cli = rd("crates/simurvan-cli/src/main.rs")

ok("the layout typing now comes first, large", "id: summary" in page and "Keyboard.titleOf(Keyboard.current)" in page and "24 * Appearance.textScale" in page)
ok("a change is said on the summary", "summary.say(root.pending)" in page)
ok("layouts are plain rows that answer (Feel)", "component LayoutRow" in page and re.search(r"Feel \{\s*selected: row\.selected\s*armed: row\.armed", page) is not None)
ok("Delete removes a layout only on a second press", "Delete again to remove" in page and re.search(r"row\.armed = true;\s*disarm\.restart\(\);", page) is not None)
ok("Alt+Up and Alt+Down move a layout", "Qt.AltModifier" in page and "Keyboard.move(row.place, by)" in page)
ok("the switch, repeat and wait step with Left and Right", all(f"id: {r}" in page for r in ["switchRow", "rateRow", "delayRow"]) and page.count("steps: true") >= 4)
ok("held keys are kept once the steps stop", "repeatLater.restart()" in page and "Keyboard.setRepeat(root.rate, root.delay)" in page)
ok("the add field lets Up and Down move on with no results", "event.accepted = false" in page)
ok("touchpad rows show only with a touchpad", page.count("Pointer.loaded && Pointer.touchpad") == 3)
for what, call in [("tap to click", "Pointer.setTap("), ("natural scrolling", "Pointer.setNatural("),
                   ("ignore while typing", "Pointer.setWhileTyping("), ("the mouse wheel", "Pointer.setMouseNatural("),
                   ("speed", "Pointer.setSpeed(")]:
    ok(f"the panel changes {what}", call in page)
ok("Enter puts the speed back to normal", "onActivated: Pointer.setSpeed(0)" in page)
ok("the service goes through simurvan pointer", '["simurvan", "pointer", "set"' in ptr and '["simurvan", "pointer", "get"]' in ptr)
ok("speed waits until the steps stop", "speedLater.restart()" in ptr)
ok("the CLI has pointer get and set", "Pointer(PointerCmd)" in cli and "pointer_panel::set(" in cli and "pointer_panel::get()" in cli)
ok("the pointer keeps its own block in input.lua", "Pointer panel (written by the panel; change it there) begin" in rs and "merge_block(&file, BEGIN, END, &line)" in rs)
ok("a touchpad is found by its name", 'contains("touchpad")' in rs and 'contains("trackpad")' in rs)
ok("no hard-coded colours", not re.search(r'"#[0-9a-fA-F]{3,8}"', page + ptr))

print(f"shell keyboard: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
