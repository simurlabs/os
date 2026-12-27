#!/bin/bash
# The bar matches COSMIC's top panel at size XS (ADR 0347): 32 px tall
# (16 px symbolic icon + 2 x 8 applet padding, panel padding 0), 16 px
# icons, cells meeting with no spacing, a capsule hover, and the sound
# and Bluetooth icons drawn from Cosmic Icons with their licence notice.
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
names = ["audio-volume-muted", "audio-volume-low", "audio-volume-medium", "audio-volume-high", "audio-volume-overamplified", "bluetooth-active", "bluetooth-disabled"]
ok("all COSMIC sound and Bluetooth icons present", all('"%s"' % n in js for n in names))
ok("COSMIC high-volume speaker path verbatim", "M7.07001 2.04997C6.86376 2.05624" in js)
ok("COSMIC Bluetooth rune path verbatim", "M8.5 0.0200195C5.453 0.0200195 3 2.69602" in js)
ok("the sound cell draws the COSMIC icon", "CosmicGlyph { name: soundCell.cosmicName" in bar)
ok("the Bluetooth cell draws the COSMIC icon", 'name: root.on ? "bluetooth-active" : "bluetooth-disabled"' in open(f"{s}/bar/BluetoothCell.qml").read())
lic = f"{s}/components/icons/LICENSE-cosmic-icons"
ok("licence notice: Cosmic Icons by System76, CC-BY-SA-4.0", os.path.exists(lic) and "System76" in open(lic).read() and "Attribution-ShareAlike 4.0" in open(lic).read() and "CC-BY-SA-4.0" in js)
bt = open(f"{s}/bar/BluetoothCell.qml").read()
# Saman 2026-12-28: a device connected shows as a small saffron dot under
# the icon, outside the glyph, so the icon itself stays the source's shape.
ok("a connected device: a dot under the icon, the glyph untouched",
   "id: linked" in bt and "visible: root.on && root.connected > 0" in bt and "color: Theme.accent" in bt
   and "anchors.top: glyph.bottom" in bt and 'name: root.on ? "bluetooth-active" : "bluetooth-disabled"' in bt)
sys.exit(fail)
PY
