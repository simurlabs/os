#!/bin/bash
# The bar matches COSMIC's top panel at size XS (ADR 0347): 32 px tall
# (16 px symbolic icon + 2 x 8 applet padding, panel padding 0), 16 px
# icons, cells meeting with no spacing, a capsule hover, and the sound
# icons drawn from Cosmic Icons with their licence notice. Bluetooth stays
# Simurvan's own rune with its four states (ADR 0272), optically matched
# to the other status icons (Saman, 2026-12-28).
set -u
cd "$(dirname "$0")/.."
python3 - <<'PY'
import json, os, re, sys
fail = 0
def ok(name, cond):
    global fail
    print(("ok   " if cond else "FAIL ") + name)
    if not cond: fail = 1
s = "shell"
bar = open(f"{s}/bar/Bar.qml").read()
theme = open(f"{s}/services/Theme.qml").read()
face = open(f"{s}/components/CellFace.qml").read()
cell = open(f"{s}/components/BarCell.qml").read()
ok("bar height 32", json.load(open(f"{s}/settings/bar.json")).get("height") == 32)
ok("symbolic icon 16 px", re.search(r"barIcon: 16\b", theme) is not None)
ok("cell padding along the bar 12 (COSMIC shrinkable padding at XS: 40 px wide icon cell)", "property real horizontalPadding: 12" in cell)
order = open(f"{s}/services/BarOrder.js").read()
ok("no spacing token between cells in the bar layout", "spacing" not in order.lower())
ok("hover wash is a capsule from a Theme token", "radius: Math.min(height / 2, Theme.radiusApplet)" in face and "radiusApplet: 160" in theme)
js = open(f"{s}/components/icons/CosmicIcons.js").read()
names = ["audio-volume-muted", "audio-volume-low", "audio-volume-medium", "audio-volume-high", "audio-volume-overamplified"]
ok("all COSMIC sound icons present", all('"%s"' % n in js for n in names))
ok("COSMIC high-volume speaker path verbatim", "M7.07001 2.04997C6.86376 2.05624" in js)
ok("no COSMIC Bluetooth icon left", "bluetooth" not in js.lower() and "M8.5 0.0200195C5.453" not in js)
ok("the sound cell draws the COSMIC icon", "CosmicGlyph { name: soundCell.cosmicName" in bar)
lic = f"{s}/components/icons/LICENSE-cosmic-icons"
lict = open(lic).read() if os.path.exists(lic) else ""
ok("licence notice: Cosmic Icons by System76, CC-BY-SA-4.0, for the sound icons only",
   "System76" in lict and "Attribution-ShareAlike 4.0" in lict and "CC-BY-SA-4.0" in js
   and "sound icons" in lict and "bluetooth" not in lict.lower())
bt = open(f"{s}/bar/BluetoothCell.qml").read()
# Saman 2026-12-28: Bluetooth goes back to Simurvan's own icon, its states
# (connected, searching, on, off) drawn in the rune; no dot beside it.
ok("the Bluetooth cell draws Simurvan's rune with its states, fitted",
   "BluetoothIcon {" in bt and "on: root.on" in bt and "connected: root.connected > 0" in bt
   and "searching: root.on && root.adapter.discovering" in bt and "size: Theme.barIcon" in bt and "fit: true" in bt)
ok("no COSMIC glyph and no separate dot in the Bluetooth cell",
   "CosmicGlyph" not in bt and "id: linked" not in bt and "Rectangle" not in bt)
bicon = open(f"{s}/components/BluetoothIcon.qml").read()
# Optically matched (Saman: it read smaller than the rest): fitted, the
# rune's ink is 14 of the 16 px box tall (the line icons' weight), not
# capped at the wide icons' row, with its stem on a pixel's middle.
ok("Bluetooth's optical size: fitted ink is 14/16 of the box, from a Theme token",
   "readonly property real k: fit ? Theme.barGlyphTall * 24 / ink.height : 1" in bicon
   and re.search(r"readonly property real barGlyphTall: 14 / 16\b", theme) is not None)
ok("Bluetooth's stem sits on a pixel's middle when fitted", "readonly property real snap:" in bicon and "+ root.snap" in bicon)
sys.exit(fail)
PY
