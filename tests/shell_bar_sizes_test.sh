#!/usr/bin/env bash
# The bar's sizes (ADR 0347): a 32 px bar, 16 px icons in 40 x 32 cells
# with no spacing, a capsule hover from a Theme token, and the Bluetooth
# rune at 15/16 of the icon box, its stem on a pixel.
#
#   tests/shell_bar_sizes_test.sh [REPO_ROOT]
set -uo pipefail
ROOT=$(cd "${1:-$(dirname "$0")/..}" && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
root = sys.argv[1]
fails = 0
def rd(p):
    return open(os.path.join(root, p), encoding="utf-8").read()
def ok(name, cond):
    global fails
    print(("ok   " if cond else "FAIL ") + name)
    fails += not cond
theme = rd("shell/services/Theme.qml")
face = rd("shell/components/CellFace.qml")
bt = rd("shell/components/BluetoothIcon.qml")
ok("the bar is 32 px", json.load(open(os.path.join(root, "shell/settings/bar.json")))["height"] == 32)
ok("every fallback for the bar's height is 32",
   all(v == "32" for d, _, fs in os.walk(os.path.join(root, "shell")) for f in fs if f.endswith(".qml")
       for v in re.findall(r"Layers\.bar\.height \|\| (\d+)", open(os.path.join(d, f), encoding="utf-8").read())))
ok("icons are 16 px", "readonly property int barIcon: 16" in theme)
ok("the hover is a capsule from a Theme token, no radius number in the cell",
   "readonly property int radiusPill:" in theme and "radius: Math.min(height / 2, Theme.radiusPill)" in face
   and not re.search(r"radius:\s*\d", face))
ok("Bluetooth is 15/16 of the box tall, its stem on a pixel's middle",
   "readonly property real barGlyphTall: 15 / 16" in theme and "tall * 24 / ink.height" in bt and "root.snap" in bt
   and "tall: Theme.barGlyphTall" in rd("shell/bar/BluetoothCell.qml"))
tracked = subprocess.run(["git", "-C", root, "ls-files", "shell/components"], capture_output=True, text=True).stdout.split()
ok("no icon file from elsewhere, no licence file for one",
   not any("/icons/" in p or "LICENSE" in p for p in tracked) and not os.path.exists(os.path.join(root, "shell/components/icons")))
ok("ADR 0347 is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0347-bar-sizes.md"))
   and "0347-bar-sizes.md" in rd("docs/adr/README.md"))
sys.exit(1 if fails else 0)
PY
s=$?
((s)) && { echo "shell bar sizes: FAIL"; exit 1; }
echo "shell bar sizes: ok"
