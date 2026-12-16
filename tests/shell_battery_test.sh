#!/usr/bin/env bash
# The Battery panel (ADR 0201), read from the files:
#  - the answer first: the percent, large, with time left or to full and
#    the power drawn, and one clear bar;
#  - three rows only: power mode, stop charging at the limit (where the
#    battery allows it, through UPower, never /sys), health with cycles;
#  - details only when asked for;
#  - it answers as ADR 0200 says: busy while the limit changes, the result
#    said on the row, refused in red, keys for the chosen row, keyboard
#    kept on the panel.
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

page = rd("shell/panels/pages/BatteryPage.qml")
row = rd("shell/components/PanelRow.qml")
icons = rd("shell/components/Icons.js")

ok("UPower gives the numbers", "Quickshell.Services.UPower" in page and "UPower.displayDevice" in page and "isLaptopBattery" in page)
ok("the percent is large", 'root.percent + "%"' in page and "40 * Appearance.textScale" in page)
ok("time left or to full is said", '" left"' in page and '"Full in "' in page and '"Fully charged"' in page)
ok("the power drawn is said in watts", '" W"' in page and "changeRate" in page)
ok("one clear bar that eases", "implicitHeight: 8" in page and "Behavior on width" in page)
ok("the bar marks where charging stops", "visible: root.limitOn" in page and "root.limitEnd / 100" in page)
ok("power mode stays", "Segmented" in page and "Status.setProfile(id)" in page)
ok("the charge limit goes through UPower", "EnableChargeThreshold" in page and "ChargeThresholdSupported" in page and "/sys/class" not in page)
ok("the charge limit shows only where supported", "visible: root.limitSupported" in page)
ok("a refused change is said in red", '"Not allowed"' in page and "armed: root.limitErr" in page)
ok("the limit row is busy while it changes", "busy: root.limitBusy" in page)
ok("health shows cycles", '" cycles"' in page and "ChargeCycles" in page and "healthPercentage" in page)
ok("details only when asked for", "property bool details: false" in page and "visible: root.details" in page)
ok("keys follow the chosen row", "hints: root.hints" in page and '"Fewer details"' in page and '"Charge to 100%"' in page)
ok("the keyboard stays on the panel", "onActiveFocusItemChanged" in page and "KeyNavigation" not in page)
ok("no battery is said plainly", "This computer runs on mains power." in page)
ok("PanelRow answers like every row", "Feel {" in row and "function say(" in row and "Key_Left" in row)
ok("there is a heart icon", '"heart":' in icons)

print(f"shell battery: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
