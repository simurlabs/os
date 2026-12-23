#!/usr/bin/env bash
# The Battery panel (ADR 0201), read from the files:
#  - the answer first: the percent, large, with time left or to full and
#    the power drawn, and one clear bar;
#  - three rows only: power mode, stop charging at the limit (where the
#    battery allows it, through UPower, never /sys), health with cycles;
#  - details only when asked for;
#  - it answers as ADR 0200 says: busy while the limit changes, the result
#    said on the row, refused in red, keys for the chosen row, keyboard
#    kept on the panel;
#  - ADR 0261: Automatic as a switch on a machine with a battery (the
#    machine's setting, through pkexec), a pick held against it said
#    quietly, and performance offered only where the hardware has it.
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
# changed (ADR 0215): how long is the large line; the percent sits under it
js = rd("shell/services/Battery.js")
ok("how long is the large line", "text: root.headline" in page and "26 * Appearance.textScale" in page and "Battery.headline(root.state)" in page)
ok("time left or to full is said", '" left"' in js and '"Full in "' in js and '"Fully charged"' in js)
ok("the power drawn is said in watts", '" W "' in js and "changeRate" in page)
ok("ADR 0215: the percent, the clock time and the power under it", "Battery.subline(root.state, root.now)" in page and '"until about "' in js and "interval: 60000" in page)
ok("ADR 0215: low is said with what to do", "Battery.warning(root.percent, root.charging, root.plugged)" in page and '"Plug in soon."' in js)
ok("ADR 0215: the charge limit changes the answer", '"Stops at "' in js and '"Held at "' in js and "limit: root.limitOn ? root.limitEnd : 0" in page)
ok("ADR 0215: history from UPower", '"GetHistory", "suu", "charge"' in page and "Battery.historyPoints(" in page and "Canvas {" in page)
ok("ADR 0277: the last 24 hours, one point each ten minutes", "readonly property int hours: 24" in page and 'String(root.hours * 3600), "144"]' in page)
ok("ADR 0215: time on power is shaded on the graph", "Battery.chargingSpans(p)" in page and '"■ on power"' in page)
ok("ADR 0215: the history is read on opening and every five minutes", "interval: 300000" in page and "readPast();" in page)
ok("ADR 0215: the power mode says what it does", "Battery.modeLine(Status.powerProfile" in page and '"Lasts longer; a little slower."' in js)
once = rd("shell/services/ChargeOnce.qml")
shellq = rd("shell/shell.qml")
ok("ADR 0278: the charge limit is three choices", "Segmented {\n            id: limitRow" in page and "Battery.limitOptions(root.limitEnd)" in page and "current: root.limitMode" in page and "root.chooseLimit(id)" in page)
ok("ADR 0278: every way goes through ChargeOnce", "ChargeOnce.choose(mode)" in page and "toggleLimit" not in page and "id: setLimit" not in page)
ok("ADR 0278: 100% once leaves a mark that outlives the shell, and the limit comes back by itself", "/simurvan/charge-once" in once and "Battery.onceDone(" in once and "ChargeOnce.active;" in shellq)
ok("ADR 0278: the threshold only through UPower, the mark only after it took", '"EnableChargeThreshold", "b", mode === "limit" ? "true" : "false"' in once and "if (code !== 0)" in once and "/sys/class" not in once)
ok("ADR 0278: nothing polls", "Timer" not in once)
ok("ADR 0215: health is a word", "Battery.healthWord(root.pack.healthPercentage)" in page and '"Replace soon"' in js)
ok("one clear bar that eases", "implicitHeight: 8" in page and "Behavior on width" in page)
ok("the bar marks where charging stops", "visible: root.limitOn" in page and "root.limitEnd / 100" in page)
ok("power mode stays", "Segmented" in page and "Status.setProfile(id)" in page)
ok("the charge limit is read through UPower", "ChargeThresholdSupported" in page and "/sys/class" not in page)
ok("the charge limit shows only where supported", "visible: root.limitSupported" in page)
ok("a refused change is said in red", '"Not allowed"' in page and 'root.limitWords === "Not allowed" ? Theme.danger' in page)
ok("the limit choice waits on ChargeOnce itself, restores included", "enabled: !ChargeOnce.busy" in page and "limitBusy" not in page)
ok("ADR 0278: the restore runs once the battery's path is there (a full battery at start)", "restoreDue: over && packPath !== \"\" && !busy && !gaveUp" in once and "onRestoreDueChanged: if (restoreDue) choose(\"limit\", true)" in once and "onOverChanged" not in once)
ok("ADR 0278: a refused restore is not retried in a loop, nor one whose mark would not go", once.count("if (root.auto) root.gaveUp = true;") == 2 and once.index("if (root.auto) root.gaveUp = true;\n                root.busy = false;") > 0 and "onActiveChanged: gaveUp = false" in once)
ok("ADR 0278: full is read on the battery whose threshold changed", "pack.state === UPowerDeviceState.FullyCharged" in once and "pack.percentage" in once and "displayDevice" not in once)
ok("ADR 0278: no mark for once means the limit goes back on", '} else if (root.want === "once") {' in once and "undo.running = true;" in once and '"EnableChargeThreshold", "b", "true"]' in once)
ok("health shows cycles", '" cycles"' in page and "ChargeCycles" in page and "healthPercentage" in page)
ok("details only when asked for", "property bool details: false" in page and "visible: root.details" in page)
ok("keys follow the chosen row", "hints: root.hints" in page and '"Fewer details"' in page and '["←→", "Charging"]' in page)
ok("the keyboard stays on the panel", "onActiveFocusItemChanged" in page and "KeyNavigation" not in page)
ok("no battery is said plainly", "This computer runs on mains power." in page)
ok("PanelRow answers like every row", "Feel {" in row and "function say(" in row and "Key_Left" in row)
ok("there is a heart icon", '"heart":' in icons)

status = rd("shell/services/Status.qml")
ok("ADR 0261: Automatic is a switch, only with a battery", 'title: "Automatic"' in page and "visible: root.auto !== null" in page and "onToggled: root.toggleAuto()" in page and "on: root.auto !== null && root.auto.on" in page)
ok("ADR 0261: the setting is the machine's, changed through pkexec", 'runRoot(["power-auto", on ? "on" : "off"]' in status and '["pkexec", "simurvan"]' in status and "Status.setPowerAuto(on" in page)
ok("ADR 0261: the status gives it", "root.powerAuto = s.power_auto ?? null" in status)
ok("ADR 0261: busy while it changes, a refusal in red", "busy: root.autoBusy" in page and "armed: root.refused === autoRow" in page and "root.refuse(autoRow)" in page)
ok("ADR 0261: a pick held against it is said quietly", "Battery.modeLine(Status.powerProfile || \"\", root.held)" in page and "Battery.held(root.auto, Status.powerProfile)" in page and '"Held until you plug in, unplug or run low."' in js)
ok("ADR 0261: performance only where the hardware has it", 'p.id !== "performance" || Status.hasPerformance' in page and "!root.profileDaemon || PowerProfiles.hasPerformanceProfile" in status)
ok("ADR 0261: Enter's word on the Automatic row", '"Choose by hand"' in page and "f === autoRow" in page)

# ADR 0270: the battery icon is the charge to scale, a bolt on the charger.
bicon = rd("shell/components/BatteryIcon.qml")
bbar = rd("shell/bar/Bar.qml")
bstatus = rd("shell/services/Status.qml")
ok("ADR 0270: the charge fills the inside to the exact level, the rest faint",
   "readonly property real fillW: iw * level" in bicon and "Math.max(1.25" not in bicon and "fillColor: root.faint" in bicon
   and "root.rect(root.ix + root.fillW, root.iy, root.iw - root.fillW, root.ih)" in bicon)
ok("ADR 0270: plugged in, a bolt cut out of the charge where they meet",
   "fillRule: ShapePath.OddEvenFill" in bicon and '(root.plugged ? root.bolt : "")' in bicon and '"zap"' not in bicon)
ok("ADR 0270: while charging the charge and the bolt are boltColor", "fillColor: root.charging ? root.boltColor : root.color" in bicon)
ok("ADR 0270: plugged is UPower's power source when it answers, else the battery's state",
   "plugged: Status.plugged" in bbar and "return !UPower.onBattery;" in bstatus and "d !== null && d.ready && d.isPresent" in bstatus
   and 'return battery !== null && battery.state !== "discharging" && battery.state !== "unknown";' in bstatus)
ok("ADR 0270: the charger in or out shows at once (UPower onBattery, one status read)",
   "target: UPower" in bstatus and "function onOnBatteryChanged()" in bstatus and "once.running = true;" in bstatus)
ok("ADR 0270: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0270-the-battery-icon-is-the-charge.md"))
   and "0270-the-battery-icon-is-the-charge.md" in rd("docs/adr/README.md"))

print(f"shell battery: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
