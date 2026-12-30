#!/usr/bin/env bash
# ADR 0299: a list has one glass that glides to the row under the pointer,
# not one glass per row. The rows (Feel) hand it their hover and where the
# pointer is; it glides on the render thread in Theme.glide (180 ms, none
# with reduced motion), arrives in place rather than sliding in from its
# last row, waits a moment over the gap between rows so it glides rather
# than blinks, follows its row when rows come or go, is lit from above
# with the shell's still light under the pointer (built only while it is
# shown), and a row outside a list keeps its own glass (ADR 0298).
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

g = rd("shell/components/GlideGlass.qml")
sl = rd("shell/components/ScrollList.qml")
feel = rd("shell/components/Feel.qml")
theme = rd("shell/services/Theme.qml")
ok("Theme: the glide takes 180 ms, none when reduced", "readonly property int glide: reducedMotion ? 0 : 180" in theme)
ok("GlideGlass: the shell's glass, its edge and its sheen", "color: Theme.glassHover" in g and "border.color: Theme.glassEdge" in g and "color: Theme.glassSheen" in g)
ok("GlideGlass: glides on the render thread (YAnimator), eased out", "YAnimator {" in g and "duration: Theme.glide" in g and "Easing.OutCubic" in g and "NumberAnimation" not in g)
ok("GlideGlass: arrives in place, glides only between rows", "enabled: root.gliding && !Theme.reducedMotion" in g and "gliding = false;" in g)
ok("GlideGlass: the light is built only while shown, at the row's pointer", "active: root.shown && root.target && root.target.hovered && !Theme.reducedMotion" in g and "root.target.pointer.x" in g)
ok("ScrollList: every list glides by default, with one GlideGlass", "property bool glide: true" in sl and sl.count("GlideGlass {") == 1)
ok("ScrollList: waits over the gap between rows (70 ms) before letting go", "function glideAway(feel)" in sl and "interval: 70" in sl and "leaving.stop();" in sl)
ok("ScrollList: the glass follows its row when rows come or go", "onImplicitHeightChanged: root.glideRefresh()" in sl)
ok("ScrollList: a refresh only moves the glass, so a row just left is still let go", "glideTarget && glidePlace(glideTarget)" in sl and "leaving.stop()" not in sl.split("function glidePlace")[1].split("function glideAway")[0])
ok("Feel: in a gliding list a row hands its hover to the list and wears none of its own",
   "list.glideTo(root);" in feel and "list.glideAway(root);" in feel and "readonly property bool lit: hovered && !armed && !list" in feel)
ok("Feel: a row tells the glass where the pointer is", "readonly property point pointer: hover.point.position" in feel)
ok("Feel: pressed still deepens under the list's glass", "root.list && root.hovered && !Ui.keysShown && press.pressed ? Theme.glassHover" in feel)
ok("Feel: the keys' cursor stays the row's own accent glass", "root.keyed ? Theme.cursorFill" in feel)
ok("ADR 0299 written and indexed", os.path.exists(os.path.join(root, "docs/adr/0299-one-glass-that-glides.md")) and "0299-one-glass-that-glides.md" in rd("docs/adr/README.md"))
ok("ScrollList: the glass follows its row's width and height and the list's width (#354 finding)",
   "function glideRefresh()" in sl and "onWidthChanged: root.glideRefresh()" in sl and "function onHeightChanged()" in sl and "target: root.glideTarget" in sl)
pp = rd("shell/panels/project/ProjectPage.qml")
ok("ProjectPage: its rows hand their hover to the list's glass (#354 finding)",
   "rowsList.glideTo(row)" in pp and "rowsList.glideAway(row)" in pp and "rowMouse.containsMouse ? Theme.glassHover" not in pp)
ok("ScrollList: glideTo gives the glass the row's bounds", "glass.at = Qt.rect(col.x + p.x, col.y + p.y, feel.width, feel.height)" in sl and "x: at.x + 1" in g and "width: Math.max(0, at.width - 2)" in g)
print(f"shell glide: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
