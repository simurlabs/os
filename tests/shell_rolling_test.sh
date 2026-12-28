#!/usr/bin/env bash
# ADR 0300: a reading's changed digits roll to their new value, up when the
# number grew and down when it fell, like an odometer; nothing else moves.
# Render-thread animators only (YAnimator), tabular figures, Theme.roll
# (240 ms, none with reduced motion), a change of length or of a non-digit
# simply shown, the value read whole by a screen reader. Used for the
# battery's big percent and the Wi-Fi and Battery reading tiles.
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
fails, passed = [], [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond: passed[0] += 1
    else: fails.append(name)
r = rd("shell/components/RollingText.qml")
theme = rd("shell/services/Theme.qml")
ok("Theme: a digit rolls in 240 ms, none when reduced", "readonly property int roll: reducedMotion ? 0 : 240" in theme)
ok("RollingText: render-thread animators only", r.count("YAnimator {") == 2 and "NumberAnimation" not in r and "Behavior on" not in r)
ok("RollingText: nothing rolls when a unit or sign changes (900 bit/s to 10 kbit/s)", 'replace(/[0-9]/g, "") === String(text).replace(/[0-9]/g, "")' in r)
ok("RollingText: up when the number grew, down when it fell", "direction = !same || isNaN(a) || isNaN(b) || a === b ? 0 : (b > a ? 1 : -1);" in r and "const d = root.direction * height;" in r)
ok("RollingText: only a changed digit rolls; anything else is simply shown", "/[0-9]/.test(ch) && /[0-9]/.test(was)" in r and "ch !== was" in r and "now.y = 0;" in r)
ok("RollingText: still with reduced motion", "!Theme.reducedMotion" in r)
ok("RollingText: each digit clipped to its own slot, tabular figures", "clip: true" in r and '"tnum": 1' in r)
ok("RollingText: the slots stay while the length does", "model: root.chars.length" in r)
ok("RollingText: a screen reader hears the value", "Accessible.name: text" in r)
ok("RollingText: keeps the baseline for what sits beside it", "baselineOffset: probe.baselineOffset" in r)
bp, wp = rd("shell/panels/battery/BatteryPage.qml"), rd("shell/panels/wifi/WifiPage.qml")
ok("Battery: the big percent rolls", "RollingText {\n                    id: big\n                    text: root.percent" in bp)
ok("Battery and Wi-Fi: the reading tiles roll", "RollingText {\n                            anchors.horizontalCenter: parent.horizontalCenter\n                            text: cell[1]" in bp
   and "RollingText {\n                            anchors.horizontalCenter: parent.horizontalCenter\n                            text: cell[1]" in wp)
ok("Battery and Wi-Fi: the tiles outlive a new reading (a count model, never the array)", "model: glance.items.length" in bp and "model: glance.items.length" in wp
   and "model: glance.items\n" not in bp and "model: glance.items\n" not in wp and "glance.items[index]" in bp and "glance.items[index]" in wp)
ok("ADR 0300 written and indexed", os.path.exists(os.path.join(root, "docs/adr/0300-digits-that-roll.md")) and "0300-digits-that-roll.md" in rd("docs/adr/README.md"))
print(f"shell rolling: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
