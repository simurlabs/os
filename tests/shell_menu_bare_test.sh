#!/usr/bin/env bash
# ADR 0372: the menu flat and bare. No greeting and no date over the
# search field; an app is its own icon, large and sharp, with no tile
# behind it; a live tile is drawn by a hairline, its icon bare; one light
# lights a whole tile (ADR 0346) and the pointer moves the one cursor, so
# Enter opens what the pointer lit and the arrows go on from there.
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

la = rd("shell/launcher/Launcher.qml")
tile = rd("shell/components/AppTile.qml")
live = rd("shell/components/LiveTile.qml")
mt = rd("shell/services/MenuText.js")
clock = rd("shell/services/Clock.qml")

ok("no greeting and no date over the search field", "greeting" not in la and "Clock.dayEn" not in la
   and "function greeting(" not in mt and "dayEn" not in clock)
ok("the head is the search field alone, the same height on every tab", re.search(r"id: head\n(?:.*\n){4,8}\s+height: 96\n", la) is not None
   and "id: title" not in la and "id: today" not in la)
ok("an app's icon stands bare: nothing is drawn behind it but the tile's light",
   "id: plate" in tile and re.search(r"Item \{\n\s+id: plate", tile) is not None and "Theme.raised" not in tile)
ok("the icon is large and drawn at whole pixels", "implicitSize: Math.round(root.well * 0.78)" in tile)
ok("one light lights the whole tile: the keys' on the chosen one, the pointer's under it",
   "readonly property bool lit: Ui.keysShown ? root.selected : hover.hovered" in tile
   and "color: root.lit ? Theme.cursorFill : \"transparent\"" in tile and "radius: Theme.radiusInner" in tile)
ok("a live tile: a hairline at rest, the same one light, its icon bare (no round well)",
   "readonly property bool lit: Ui.keysShown ? root.selected : hover.hovered" in live
   and "color: root.lit ? Theme.cursorFill : \"transparent\"" in live and "border.color: root.lit ? Theme.cursorEdge : Theme.border" in live
   and "radius: height / 2" not in live and "Theme.accentSoft" not in live)
ok("a live tile chosen without the keys no longer lights beside the pointer's", "|| root.selected" not in live)
ok("tiles say when the pointer comes onto them, only after a real move",
   all("signal pointed" in f and "onHoveredChanged: if (hovered && !Ui.keysShown)\n            root.pointed()" in f for f in (tile, live)))
ok("the pointer moves the one cursor: home, the grid and the rows, never while the keys have it",
   "function pointHome(i) {\n        if (Ui.keysShown" in la and "function pointAt(i) {\n        if (Ui.keysShown" in la
   and la.count("onPointed: win.pointHome(") == 2 and la.count("win.pointHome(win.rowA + parent.index)") == 4
   and "onPointed: win.pointAt(app.index)" in la and "win.pointAt(row.index);" in la)
ok("a section header is never the cursor", 'win.results[i].kind === "Header"' in la)

print(f"shell menu bare: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
