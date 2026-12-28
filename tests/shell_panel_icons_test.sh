#!/usr/bin/env bash
# ADR 0295: every panel opens on its own icon, large, before its answer:
#  - the bar's own glyph for it (Sound's speaker, the battery, the Wi-Fi
#    fan, the Bluetooth rune, the screen), drawn at 44 px, with the state
#    the bar shows (the volume's waves, the charge and the bolt, the
#    signal, connected or not);
#  - in the text's own colour, no tile and no accent (Saman, 2026-12-23,
#    23:45), grey or red where the answer is (muted, off, low);
#  - 12 px from the answer beside it.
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

def glyph(src, kind):
    m = re.search(kind + r" \{\s*id: (?:glyph|badge)\b(.*?)\n\s{12,16}\}", src, re.S)
    return m.group(1) if m else ""

pages = {p: rd(f"shell/panels/{p.lower()}/{p}Page.qml") for p in ("Sound", "Battery", "Wifi", "Bluetooth", "Display")}
kinds = {"Sound": "SoundIcon", "Battery": "BatteryIcon", "Wifi": "WifiIcon", "Bluetooth": "BluetoothIcon", "Display": "Icon"}
for p, k in kinds.items():
    g = glyph(pages[p], k)
    ok(f"{p}: opens on its own icon, 44 px, first on the left", g != "" and "size: 44" in g and "anchors.left: parent.left" in g)
    ok(f"{p}: the icon in the text's colour, no tile, no accent", g != "" and "Theme.text" in g and "Theme.accent" not in g and "Rectangle" not in g)
    ok(f"{p}: the answer stands 12 px after it", re.search(r"anchors\.left: (glyph|badge)\.right\s*\n\s*anchors\.leftMargin: 12", pages[p]) is not None)

s = glyph(pages["Sound"], "SoundIcon")
ok("Sound: the waves follow the volume, crossed and grey when muted or at zero, as on the bar (#349 review)", "volume: root.sink && root.sink.audio ? root.sink.audio.volume : 0" in s and "muted: hero.muted || volume === 0" in s and "color: muted ? Theme.muted : Theme.text" in s)
b = glyph(pages["Battery"], "BatteryIcon")
ok("Battery: filled to the charge, the bolt on the charger, red when low", "percent: root.percent" in b and "charging: root.charging" in b and "plugged: Status.plugged" in b and "root.low ? Theme.danger" in b)
w = glyph(pages["Wifi"], "WifiIcon")
ok("Wi-Fi: the bar's live state: lit to its signal, struck through with none (#349 review)", "readonly property bool none: Status.wifi === null || !Status.wifi.enabled || !Status.wifi.ssid" in w and "level: none ? 0 : Status.wifiLevel" in w and "off: none" in w)
ok("Wi-Fi: the name and the pill under it line up after the icon", "anchors.left: sumName.left" in pages["Wifi"] and "implicitHeight: sumName.y + sumName.implicitHeight" in pages["Wifi"])
t = glyph(pages["Bluetooth"], "BluetoothIcon")
ok("Bluetooth: on, connected and looking as on the bar", "on: root.on" in t and "connected: root.on && root.connected.length > 0" in t and "searching: root.on && root.adapter !== null && root.adapter.discovering" in t)
d = pages["Display"]
ok("Display: the screen, and the brightness large beside it (else the screen's name)", 'name: "monitor"' in glyph(d, "Icon") and "Status.brightness !== null ? Math.round(Status.brightness || 0) : (root.cur ? Display.screenTitle(root.cur) : \"Display\")" in d)
ok("Display: a long screen name is shortened after the icon, never cut at the edge (#349 review)", "anchors.right: parent.right" in d and "width: Math.min(implicitWidth, heroRow.width - (heroUnit.visible ? heroUnit.width + heroRow.spacing : 0))" in d and "elide: Text.ElideRight" in d)
ok("the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0295-every-panel-opens-on-its-own-icon.md"))
   and "0295-every-panel-opens-on-its-own-icon.md" in rd("docs/adr/README.md"))

n = len(fails)
print(f"shell panel icons: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
