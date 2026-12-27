#!/usr/bin/env bash
# ADR 0302: glass sliders. The groove is the shell's glass (fill and
# edge); while the hand holds a sound slider its value shows in a small
# glass pane above the knob (following it in the same frame, inside the
# track, render-thread fade, never at rest); on a line past 100 the hand
# is held at 100 within 3 points; the keys step as before.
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
v, l, b = rd("shell/components/VolumeRow.qml"), rd("shell/components/LineSlider.qml"), rd("shell/components/SliderBubble.qml")
ok("VolumeRow: the groove is the shell's glass", "color: Theme.glassHover; border.width: 1; border.color: Theme.glassEdge" in v and "0.14) }" not in v)
ok("LineSlider: the groove is the shell's glass", "color: Theme.glassHover" in l and "border.color: Theme.glassEdge" in l)
ok("SliderBubble: glass, stays inside the track, follows the knob", "border.color: Theme.glassEdge" in b and "x: Math.max(0, Math.min(span - width, at - width / 2))" in b)
ok("SliderBubble: fades on the render thread, drawn from the first frame of a drag, never there at rest", "OpacityAnimator {" in b and "opacity: shown ? 1 : 0" in b and "visible: shown || fade.running" in b and "id: fade" in b and "NumberAnimation" not in b)
ok("VolumeRow: the value shows only while the hand holds it", "shown: knobMouse.pressed && !root.muted" in v and "at: knob.x + knob.width / 2" in v)
ok("VolumeRow: the hand is held at 100 within 3 points, only on a line past 100", "return root.max > 100 && Math.abs(v - 100) < 3 ? 100 : v;" in v
   and "root.set(root.magnet((mouse.x - root.pad) / track.full))" in v)
ok("VolumeRow: the keys still step as before (no magnet)", v.count("root.magnet(") == 2)
ok("ADR 0302 written and indexed", os.path.exists(os.path.join(root, "docs/adr/0302-glass-sliders.md")) and "0302-glass-sliders.md" in rd("docs/adr/README.md"))
print(f"shell sliders: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
