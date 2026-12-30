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
theme = rd("shell/services/Theme.qml")
la = rd("shell/launcher/Launcher.qml")

ok("a list's room for a row's light is its bleed and a pixel (Theme.rowRoom)", "readonly property int rowRoom: rowBleed + 1" in theme)
ok("a row's light keeps its exact shape (the slider's fit is measured from it, ADR 0350)",
   re.search(r'objectName: "rowGlass"\n\s+anchors\.fill: parent\n\s+// Softly', feel) is not None and "x: at.x\n" in glide and "width: at.width\n" in glide)
ok("the menu's results highlight is a pixel inside its row",
   re.search(r"highlight: Item \{\n(?:\s*//.*\n)*\s+Rectangle \{\n\s+anchors\.fill: parent\n\s+anchors\.margins: 1\n", la) is not None)
ok("the live tiles fit with a pixel to spare on each side", "MenuText.fit(content.width - 4," in la)
ok("the live tiles' row sits on a whole pixel", "x: Math.round((parent.width - width) / 2)" in la)
ok("the menu's pages give a row's light its room", re.search(r"id: pageScroll\n\s+anchors\.fill: parent\n(?:\s*//.*\n)*\s+bleed: Theme\.rowRoom\n", la) is not None)

# Every list whose rows wear Feel gives their light its room: the menu's
# page list by bleed alone (its rows move in), every other by bleed with
# its sides pulled out as far, so its rows stay where they were.
import glob
_all = sorted(glob.glob(os.path.join(root, "shell", "**", "*.qml"), recursive=True))
lit = set()
for f in _all:
    src = open(f, encoding="utf-8").read()
    if "Feel {" in src and "component " not in src:
        lit.add(os.path.basename(f)[:-4])
    for m in re.finditer(r"\bcomponent (\w+):", src):
        nxt = src.find("component ", m.end())
        if "Feel {" in src[m.end():nxt if nxt > 0 else len(src)]:
            lit.add(m.group(1))
ok("the rows that light are known (Feel, PanelRow, AppRow, WifiRow ...)", {"PanelRow", "AppRow"} <= lit)
for f in sorted(glob.glob(os.path.join(root, "shell", "**", "*.qml"), recursive=True)):
    rel = os.path.relpath(f, root)
    if rel.endswith("components/ScrollList.qml"):
        continue
    src = open(f, encoding="utf-8").read()
    for m in re.finditer(r"\n([ \t]*)ScrollList \{\n", src):
        end = src.find("\n" + m.group(1) + "}", m.end())
        block = src[m.end():end]
        # Only its own lines, not the rows inside it.
        own = "\n".join(l for l in block.split("\n") if l.startswith(m.group(1) + "    ") and not l.startswith(m.group(1) + "     "))
        if "glideTo(" not in block and "Feel {" not in block and not any(re.search(r"\b" + t + r" \{", block) for t in lit):
            continue
        if "id: pageScroll" in own:
            ok(f"{rel}: the menu's page list gives a row's light its room", "bleed: Theme.rowRoom" in own)
        else:
            ok(f"{rel}: a list of rows that light gives the light its room, the rows kept in place",
               "bleed: Theme.rowRoom" in own and "Layout.leftMargin: -Theme.rowRoom" in own and "Layout.rightMargin: -Theme.rowRoom" in own)

# The live tiles as the menu lays them out: each its width rounded, 12 px
# apart, fitted to the room less 4; at every room where they are not held
# at their least size they leave at least a pixel each side.
import subprocess, json
mt = os.path.join(root, "shell/services/MenuText.js")
js = """
const fs = require("fs");
const M = new Function(fs.readFileSync(process.argv[1], "utf8").replace(/^\\.pragma library\\s*/m, "") + "\\nreturn { fit };")();
const out = [];
for (const n of [3, 4]) {
  const bases = n === 4 ? [172, 260, 172, 172] : [172, 260, 172];
  for (let room = 500; room <= 1400; room += 0.25) {
    const f = M.fit(room - 4, (172 * (n - 1) + 260) / n, n, 12, 0.6);
    if (f <= 0.6) continue;
    const w = bases.reduce((a, b) => a + Math.round(b * f), 0) + 12 * (n - 1);
    const x = Math.round((room - w) / 2);
    if (x < 1 || x + w > room - 1) out.push([n, room, w, x]);
  }
}
console.log(JSON.stringify(out.slice(0, 3)));
"""
try:
    r = subprocess.run(["node", "-e", js, mt], capture_output=True, text=True, timeout=30)
    bad = json.loads(r.stdout.strip() or "null")
except (OSError, ValueError, subprocess.SubprocessError) as e:
    bad, r = None, None
ok("the live tiles keep a pixel each side at every room from 500 to 1400 px" + ("" if bad == [] else f" (first misses: {bad}; {r.stderr[:200] if r else ''})"), bad == [])

print(f"shell closed edges: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
