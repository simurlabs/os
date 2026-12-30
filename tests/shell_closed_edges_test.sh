#!/usr/bin/env bash
# ADR 0372 (note): every light is a closed box. A glass as wide as its list
# lost its side edges to the list's clip at a fractional scale (125 %), and
# the menu's outer live tile lost its hairline at the edge of the room. Each
# light is drawn a pixel inside its row or tile, and the live tiles fit with
# a pixel to spare on each side, on a whole pixel.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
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

feel = rd("shell/components/Feel.qml")
glide = rd("shell/components/GlideGlass.qml")
tile = rd("shell/components/AppTile.qml")
la = rd("shell/launcher/Launcher.qml")

ok("a row's glass is drawn a pixel inside the row", re.search(r'objectName: "rowGlass"\n\s+anchors\.fill: parent\n(?:\s*//.*\n)*\s+anchors\.margins: 1\n', feel) is not None)
ok("its sheen stays just inside the glass's top edge", "anchors.topMargin: 2" in feel)
ok("the list's one gliding glass is a pixel inside the row on every side",
   "x: at.x + 1" in glide and "y: at.y + 1" in glide and "width: Math.max(0, at.width - 2)" in glide and "height: Math.max(0, at.height - 2)" in glide)
ok("a tile's light is a pixel inside the tile", re.search(r"Rectangle \{\n\s+anchors\.fill: parent\n\s+anchors\.margins: 1\n\s+radius: Theme\.radiusInner", tile) is not None)
ok("the menu's results highlight is a pixel inside its row",
   re.search(r"highlight: Item \{\n(?:\s*//.*\n)*\s+Rectangle \{\n\s+anchors\.fill: parent\n\s+anchors\.margins: 1\n", la) is not None)
ok("the live tiles fit with a pixel to spare on each side", "MenuText.fit(content.width - 4," in la)
ok("the live tiles' row sits on a whole pixel", "x: Math.round((parent.width - width) / 2)" in la)

print(f"shell closed edges: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
