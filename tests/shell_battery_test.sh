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

page = rd("shell/panels/battery/BatteryPage.qml")
row = rd("shell/components/PanelRow.qml")
icons = rd("shell/components/Icons.js")

ok("UPower gives the numbers", "Quickshell.Services.UPower" in page and "UPower.displayDevice" in page and "isLaptopBattery" in page)
js = rd("shell/services/Battery.js")
seg = rd("shell/components/Segmented.qml")
# changed (ADR 0286): only what a person needs. The percent is the large
# line; beside it how long, and under that only the clock time.
ok("ADR 0286: the percent, large", "text: root.percent" in page and "40 * Appearance.textScale" in page and "26 * Appearance.textScale" not in page)
ok("ADR 0286: beside it how long, and when", "root.headline" in page and "Battery.clockLine(root.state, root.now)" in page and "interval: 60000" in page and '"Until "' in js and '"Full at "' in js)
ok("time left or to full is said", '" left"' in js and '"Full in "' in js and '"Fully charged"' in js)
ok("ADR 0286: no watts, no cycles, no details, no words under the modes", '" W "' not in page and "ChargeCycles" not in page and "details" not in page and "modeLine(" not in page.replace("Accessible.description: Battery.modeLine", ""))
ok("ADR 0286: low is said in place of how long, with what to do", "root.warning !== \"\" ? root.warning : root.headline" in page and '"Plug in soon"' in js)
ok("ADR 0215: the charge limit changes the answer", '"Stops at "' in js and '"Held at "' in js and "limit: root.limitOn ? root.limitEnd : 0" in page)
ok("ADR 0286: the title only with a way back", 'visible: showBack' in page and 'title: "Battery"' in page)
ok("ADR 0286: no key hints row; the keys still work", "KeyHints" not in page and "Keys.onPressed" in seg)
# The last day as one curve (ADR 0277, ADR 0286).
ok("ADR 0215: history from UPower", '"GetHistory", "suu", "charge"' in page and "Battery.historyPoints(" in page and "Canvas {" in page)
# changed (ADR 0292): one 24 h read; the view shows 6 or 24 hours of it.
ok("ADR 0277: the last 24 hours, one point each ten minutes", "readonly property int span: 24" in page and 'String(root.span * 3600), "144"]' in page)
ok("ADR 0215: the history is read on opening and every five minutes", "interval: 300000" in page and "readPast();" in page)
ok("ADR 0286 (#340 review): the dot ends in the curve's own colour, room kept below", "const now = e.charging ? power : line;" in page and "Battery.plotArea(width, height, r)" in page)
ok("ADR 0286 (#340 review): a screen reader hears the warning too", 'Accessible.name: root.percent + " percent. " + (root.warning !== ""' in page)
# changed (ADR 0292): the curve runs through UPower's own readings, not softened ones.
ok("ADR 0286: a smooth curve that never overshoots, ending at the charge shown", "Battery.smoothSegments(p)" in page and "bezierCurveTo" in page and "Battery.withNow(root.history, root.percent" in page and "Battery.soften(" not in page)
ok("ADR 0286: green on power, a fading wash, a glow, a dot at now", "Battery.chargingSpans(p)" in page and "c.clip()" in page and "createLinearGradient" in page and "c.arc(ex, ey" in page and "Qt.alpha(col, 0.14)" in page)
# changed (ADR 0292): faint lines at 25/50/75 and the hours under the curve; still no legend.
ok("ADR 0286: no legend on the curve", '"■ on power"' not in page and '" hours ago"' not in page)
# changed (ADR 0296): the slim bar is now always under the answer; before a history the history is hidden.
ok("ADR 0286: one slim bar that eases, marked where charging stops", "Behavior on width" in page and "visible: root.limitOn && root.limitEnd > 0 && root.limitEnd < 100" in page and "root.limitEnd / 100" in page)
ok("ADR 0286: buttons: a hairline well and a gliding pill in the accent", "id: pill" in seg and "Behavior on x" in seg and "Gradient.Horizontal" in seg and "Theme.base" in seg and "hoverEnabled: true" in seg)
ok("ADR 0286: the pill follows right to left", "root.LayoutMirroring.enabled ? root.options.length - 1 - at : at" in seg)
once = rd("shell/services/ChargeOnce.qml")
shellq = rd("shell/shell.qml")
ok("ADR 0278: the charge limit is three choices", "id: limitRow" in page and "Battery.chargeOptions(root.limitEnd)" in page and "current: root.limitMode" in page and "root.chooseLimit(id)" in page)
ok("ADR 0278: every way goes through ChargeOnce", "ChargeOnce.choose(mode)" in page and "toggleLimit" not in page and "id: setLimit" not in page)
ok("ADR 0278: 100% once leaves a mark that outlives the shell, and the limit comes back by itself", "/simurvan/charge-once" in once and "Battery.onceDone(" in once and "ChargeOnce.active;" in shellq)
ok("ADR 0278: the threshold only through UPower, the mark only after it took", '"EnableChargeThreshold", "b", mode === "limit" ? "true" : "false"' in once and "if (code !== 0)" in once and "/sys/class" not in once)
ok("ADR 0278: nothing polls", "Timer" not in once)
ok("ADR 0286: health only when worn", "Battery.wornLine(root.pack.healthPercentage)" in page and 'visible: worn.text !== ""' in page and '"Battery needs replacing"' in js)
ok("power mode stays", "Segmented" in page and "Status.setProfile(id)" in page and "Battery.modeOptions(Status.hasPerformance)" in page)
ok("the charge limit is read through UPower", "ChargeThresholdSupported" in page and "/sys/class" not in page)
ok("the charge limit shows only where supported", "visible: root.limitSupported" in page)
ok("a refused change is said in red, in its place for a moment", '"Not allowed"' in page and 'root.limitWords === "Not allowed" ? Theme.danger' in page and 'visible: root.limitWords !== ""' in page)
ok("the limit choice waits on ChargeOnce itself, restores included", "enabled: !ChargeOnce.busy" in page and "limitBusy" not in page)
ok("ADR 0278: the restore runs once the battery's path is there (a full battery at start)", "restoreDue: over && packPath !== \"\" && !busy && !gaveUp" in once and "onRestoreDueChanged: if (restoreDue) choose(\"limit\", true)" in once and "onOverChanged" not in once)
ok("ADR 0278: a refused restore is not retried in a loop, nor one whose mark would not go", once.count("if (root.auto) root.gaveUp = true;") == 2 and once.index("if (root.auto) root.gaveUp = true;\n                root.busy = false;") > 0 and "onActiveChanged: gaveUp = false" in once)
ok("ADR 0278: full is read on the battery whose threshold changed", "pack.state === UPowerDeviceState.FullyCharged" in once and "pack.percentage" in once and "displayDevice" not in once)
ok("ADR 0278: no mark for once means the limit goes back on", '} else if (root.want === "once") {' in once and "undo.running = true;" in once and '"EnableChargeThreshold", "b", "true"]' in once)
ok("the keyboard stays on the panel", "onActiveFocusItemChanged" in page and "KeyNavigation" not in page)
ok("no battery is said plainly", "This computer runs on mains power." in page)
ok("PanelRow answers like every row", "Feel {" in row and "function say(" in row and "Key_Left" in row)
ok("there is a heart icon", '"heart":' in icons)
ok("ADR 0286: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0286-the-battery-panel-only-what-is-needed.md"))
   and "0286-the-battery-panel-only-what-is-needed.md" in rd("docs/adr/README.md"))

status = rd("shell/services/Status.qml")
ok("ADR 0261: Automatic is a switch, only with a battery", 'title: "Automatic"' in page and "visible: root.auto !== null" in page and "onToggled: root.toggleAuto()" in page and "on: root.auto !== null && root.auto.on" in page)
ok("ADR 0261: the setting is the machine's, changed through pkexec", 'runRoot(["power-auto", on ? "on" : "off"]' in status and '["pkexec", "simurvan"]' in status and "Status.setPowerAuto(on" in page)
ok("ADR 0261: the status gives it", "root.powerAuto = s.power_auto ?? null" in status)
ok("ADR 0261: busy while it changes, a refusal in red", "busy: root.autoBusy" in page and "armed: root.refused === autoRow" in page and "root.refuse(autoRow)" in page)
ok("ADR 0261: a pick held against it is said quietly", "Battery.modeLine(Status.powerProfile || \"\", root.held)" in page and "Battery.held(root.auto, Status.powerProfile)" in page and '"Held until you plug in, unplug or run low."' in js)
ok("ADR 0261: performance only where the hardware has it", 'p.id !== "performance" || hasPerformance' in js and "Battery.modeOptions(Status.hasPerformance)" in page and "!root.profileDaemon || PowerProfiles.hasPerformanceProfile" in status)
# changed (ADR 0286): no key hints; the Automatic row keeps the keyboard.
ok("ADR 0261: the Automatic row keeps the keyboard", "f === autoRow" in page and "onActivated: root.toggleAuto()" in page)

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

# ADR 0292: the history, clean and exact.
hist = page[page.index("ADR 0292: a hairline sets the history apart"):page.index("ADR 0290: a hairline between the panel's parts.")] if "ADR 0292: a hairline sets the history apart" in page else ""
ok("ADR 0292: a hairline above the history", hist.startswith("ADR 0292: a hairline sets the history apart") and "Hairline {" in hist[:200])
ok("ADR 0292: faint lines at 25, 50 and 75 percent", "for (const q of [0.25, 0.5, 0.75])" in hist and "c.setLineDash([1, 3])" in hist and "if (limit && Math.abs(q - root.limitEnd / 100) < 0.06)" in hist)
ok("ADR 0292: the hours under the curve and Now at its end", "Battery.hourTicks(root.readAt - root.hours * 3600, root.readAt, root.hours)" in hist and 'text: "Now"' in hist)
ok("ADR 0292: a bolt on each stretch on power, on the line", "Battery.boltSpots(spans" in hist and "Battery.curveY(segs, bx)" in hist and "c.fillStyle = power;" in hist)
ok("ADR 0292: mouse, drag and keys point at an exact reading", "hoverEnabled: true" in hist and "onPositionChanged: mouse => past.pointAt(mouse.x)" in hist and "onPressed: mouse => past.pointAt(mouse.x)" in hist and "Battery.nearest(pts" in hist and "Qt.Key_Home" in hist and "Qt.Key_End" in hist and "Qt.Key_Escape" in hist)
# changed (#346 review): right to left comes from the session (Ui.rightToLeft), not a mirroring no host turns on.
ok("ADR 0292 (#346 review): right to left, the keys, the curve, the hours, the pointer and the head all mirror", "readonly property bool rtl: Ui.rightToLeft" in hist and "past.rtl ? Qt.Key_Right : Qt.Key_Left" in hist and "LayoutMirroring.enabled" not in hist.replace("LayoutMirroring.enabled: past.rtl", "")
   and "c.translate(width, 0);" in hist and "c.scale(-1, 1);" in hist and "onRtlChanged: requestPaint()" in hist
   and "Battery.pixelAt(modelData.x, hoursRow.width, hoursRow.w, past.rtl)" in hist and "Battery.shareAt(px, width, a.w, rtl)" in hist
   and "x: past.rtl ? 0 : parent.width - width" in hist and "LayoutMirroring.enabled: past.rtl" in hist and "LayoutMirroring.childrenInherit: true" in hist)
ok("ADR 0292 (#346 review): a range with no readings keeps its switch and says so", hist.count("visible: root.has && root.anyPast") == 2
   and "readonly property bool anyPast: Battery.historyPoints(root.rows, root.readAt - root.span * 3600, root.readAt).length > 0" in page
   and "Battery.rangeWords(root.hours, past.pts.length < 2)" in hist and "visible: root.has && past.pts.length > 1" not in hist)
ok("ADR 0292 (#346 review): the readout reads the live clock", "readonly property real nowS: Math.floor(root.now / 1000)" in page
   and "Battery.whenWords(pastHead.at.t, root.nowS)" in hist and "Battery.readingLine(past.pts[past.at], root.nowS)" in hist and "root.readAt)" not in hist.split("hourTicks")[0].replace("root.readAt - root.span * 3600, root.readAt)", ""))
ok("ADR 0292: the reading said over the curve and to a screen reader", "Battery.whenWords(pastHead.at.t, root.nowS)" in hist and "Battery.readingLine(past.pts[past.at], root.nowS)" in hist and "activeFocusOnTab: pts.length > 1" in hist and "Accessible.focusable: true" in hist and 'Accessible.name: "Battery history, last " + root.hours + " hours"' in hist)
ok("ADR 0292: the range switch, from one read", "id: range" in hist and "Battery.rangeOptions()" in hist and "onChosen: id => root.hours = Number(id)" in hist and "Battery.historyPoints(root.rows, root.readAt - root.hours * 3600, root.readAt)" in page)
ok("ADR 0292: the dot at now stays, the pointed reading has its own", "dot(ex, ey, now)" in hist and "dot(X(q.x), Y(q.y), qc)" in hist)
ok("ADR 0292: reduced motion: the new range does not fade", "if (!Theme.reducedMotion)" in hist)
ok("ADR 0292: the keyboard comes back to the history", "f === past || f === range" in page)
ok("ADR 0292: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0292-the-battery-history-exact-and-readable.md"))
   and "0292-the-battery-history-exact-and-readable.md" in rd("docs/adr/README.md"))

# ADR 0296: the battery at a glance.
ok("0296: a slim charge bar under the answer, coloured by state, with the limit's notch",
   "color: root.low ? Theme.danger : (root.charging || root.full || root.plugged ? Theme.success : Theme.accent)" in page
   and "visible: root.limitOn && root.limitEnd > 0 && root.limitEnd < 100" in page)
ok("0296: four readings in one row of equal tiles, each left out when not given",
   'root.watts > 0.05 ? ["zap"' in page and 'root.pack && root.pack.energyCapacity > 0 ? ["battery"' in page
   and 'root.anyPast ? ["history"' in page and 'root.pack.healthPercentage > 0 ? ["heart"' in page
   and ".filter(x => x !== null)" in page
   and "width: (glance.width - glance.spacing * (glance.items.length - 1)) / glance.items.length" in page)
ok("0296: the charge choices and the power mode are separate buttons",
   "property bool apart: false" in seg and "visible: at >= 0 && !root.apart" in seg and page.count("apart: true") == 2)
ok("0296 (#350 review): one charge bar: the history is hidden, not a second bar, before UPower has one",
   "visible: root.has && pts.length > 1" in page and "visible: past.pts.length <= 1" not in page)
ok("0296: the history's wash stays clear to a solid floor at 0 %",
   "g.addColorStop(1, Qt.alpha(col, 0.22));" in page and "Qt.alpha(col, 0));" not in page
   and "c.lineTo(X(1), floor);" in page and "// The floor the wash stands on: 0 %, one solid line." in page)
ok("0296: the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0296-the-battery-at-a-glance.md")) and "0296-the-battery-at-a-glance.md" in rd("docs/adr/README.md"))
print(f"shell battery: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
