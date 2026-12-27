#!/usr/bin/env bash
# The bar's sizes (ADR 0347): a 32 px bar, 16 px icons in 40 x 32 cells
# with no spacing, a capsule hover from a Theme token, and the Bluetooth
# rune at 15/16 of the icon box, its stem on a screen pixel's middle at
# any scale (PixelSnap.js, run with node at 100, 125, 150 and 200%).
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
cell = rd("shell/components/BarCell.qml")
pad = re.search(r"property real horizontalPadding: (\d+)", cell)
icon = re.search(r"readonly property int barIcon: (\d+)", theme)
ok("an icon-only status cell is 40 px wide: the 16 px icon and its padding on each side",
   pad is not None and icon is not None and int(icon.group(1)) + 2 * int(pad.group(1)) == 40
   and "Math.ceil(row.implicitWidth + horizontalPadding * 2" in cell)
ok("a cell is the bar's thickness tall, 32 px", ": Ui.barThickness" in cell
   and "readonly property int barThickness: Layers.bar.height || 32" in rd("shell/services/Ui.qml"))
bar = rd("shell/bar/Bar.qml")
ok("no status cell sets its own padding or spacing",
   not re.search(r"BarCell \{[^}]*?(horizontalPadding|columnSpacing)\s*:", bar)
   and not re.search(r"horizontalPadding\s*:", rd("shell/bar/BluetoothCell.qml")))
lay = subprocess.run(["node", "-e", '''
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\\.pragma.*$/m, "");
const m = {}; new Function("exports", src + "\\n;exports.layout = layout;")(m);
const r = m.layout({ start: [], center: [], end: ["sound", "bluetooth", "wifi"] },
    { sound: 40, bluetooth: 40, wifi: 40 }, 1000, 0).places;
console.log(JSON.stringify([r.sound.start, r.bluetooth.start, r.wifi.start]));
''', os.path.join(root, "shell/services/BarOrder.js")], capture_output=True, text=True)
ok("neighbouring 40 px cells meet with no gap (BarOrder.layout): " + (lay.stdout.strip() or lay.stderr.strip()[-200:]),
   lay.stdout.strip() == "[880,920,960]")
snapjs = os.path.join(root, "shell/components/PixelSnap.js")
res = subprocess.run(["node", "-e", '''
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\\.pragma.*$/m, "");
const m = {}; new Function("exports", src + "\\n;exports.shift = shift;")(m);
let bad = [];
for (const r of [1, 1.25, 1.5, 2]) for (let i = 0; i < 400; i++) {
    const at = i * 0.137;
    const d = m.shift(at, r), px = (at + d) * r;
    if (Math.abs(px - Math.floor(px) - 0.5) > 1e-6 || Math.abs(d * r) > 0.5 + 1e-6) bad.push([r, at, d]);
}
console.log(bad.length ? "bad " + JSON.stringify(bad.slice(0, 3)) : "ok");
''', snapjs], capture_output=True, text=True) if os.path.exists(snapjs) else None
ok("PixelSnap.shift puts a stroke on a screen pixel's middle at 100/125/150/200%, by at most half a screen pixel",
   res is not None and res.stdout.strip() == "ok")
ok("the Bluetooth stem is snapped in screen pixels, at its place in the window",
   'import "PixelSnap.js" as PixelSnap' in bt and "PixelSnap.shift(origin + stemX, ratio)" in bt
   and "ratio: QsWindow.window" in rd("shell/bar/BluetoothCell.qml"))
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
