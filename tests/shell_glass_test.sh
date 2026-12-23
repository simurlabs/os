#!/usr/bin/env bash
# ADR 0298: one way for anything to answer the pointer and the keys, our
# own: glass tinted by the text's colour (7 % with a 1 px edge at 20 %),
# lit from above by a finer line, a still radial light under the pointer,
# a deeper glass while pressed, and the keyboard's cursor in the accent's
# glass so it is never mistaken for the pointer. It arrives in 90 ms and
# leaves in 240 ms; none with reduced motion. Every row (Feel), tile,
# button, icon button, list row, tab and segment speaks it, and no
# component keeps its own "a tone lighter" hover.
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

theme = rd("shell/services/Theme.qml")
for tok, val in [("glassHover", "Qt.alpha(text, 0.07)"), ("glassEdge", "Qt.alpha(text, 0.20)"), ("glassSheen", "Qt.alpha(text, 0.12)"),
                 ("glassLight", "Qt.alpha(text, 0.10)"), ("glassPressed", "Qt.alpha(text, 0.13)"),
                 ("cursorFill", "Qt.alpha(accent, 0.12)"), ("cursorEdge", "Qt.alpha(accent, 0.55)")]:
    ok("Theme: " + tok + " is " + val, "readonly property color " + tok + ": " + val in theme)
ok("Theme: the glass arrives in 90 ms and leaves in 240 ms, none when reduced",
   "readonly property int glassIn: reducedMotion ? 0 : 90" in theme and "readonly property int glassOut: reducedMotion ? 0 : 240" in theme)

feel = rd("shell/components/Feel.qml")
ok("Feel: glass under the pointer, deeper while pressed", "root.lit && press.pressed ? Theme.glassPressed : root.lit ? Theme.glassHover" in feel)
ok("Feel: the keys' cursor in the accent's glass and edge", "root.selected ? Theme.cursorFill" in feel and "root.selected ? Theme.cursorEdge" in feel)
ok("Feel: a 1 px edge that never relayouts (always 1, coloured by state)", "border.width: root.armed ? 0 : 1" in feel and "Theme.glassEdge" in feel)
ok("Feel: lit from above by a fine line fading to the ends", "color: Theme.glassSheen" in feel and "orientation: Gradient.Horizontal" in feel)
ok("Feel: a still light under the pointer, the shell's own Light, clipped to the row", "Light {" in feel and "period: 0" in feel and "drift: 0" in feel
   and "cx: hover.point.position.x" in feel and "clip: true" in feel and "!Theme.reducedMotion" in feel)
ok("Feel: the light is built only for the row under the pointer", "active: root.hovered && !Theme.reducedMotion" in feel and "sourceComponent: Light {" in feel)
ok("Feel: fades by render-thread animators, never script per frame", "NumberAnimation" not in feel and feel.count("OpacityAnimator") >= 2)
ok("Feel: quick in, soft out", "root.lit || root.selected ? Theme.glassIn : Theme.glassOut" in feel)
ok("Feel: busy and armed answers kept", "color: Theme.accent" in feel and "Theme.dangerSoft" in feel)

for f, must in [("ToolTile", "Theme.glassHover"), ("Button", "Theme.glassHover"), ("IconButton", "Theme.glassHover"), ("ListRow", "Theme.glassHover"),
                ("LiveTile", "Theme.glassHover"), ("AppTile", "Theme.glassHover"), ("MenuTab", "Theme.glassHover"), ("PageHeader", "Theme.glassHover"),
                ("Segmented", "Theme.glassHover")]:
    t = rd("shell/components/" + f + ".qml")
    ok(f + " speaks the glass under the pointer", must in t)
    ok(f + " keeps no hover of its own (a tone lighter or plain raised)", "Qt.lighter(Theme.raised" not in t and not re.search(r"(containsMouse|hovered)\s*\?\s*Theme\.raised\b", t))
for f in ["ToolTile", "Button", "IconButton", "ListRow", "MenuTab"]:
    ok(f + " deepens while pressed", "Theme.glassPressed" in rd("shell/components/" + f + ".qml"))
# Pages and the launcher too: no hover of their own anywhere in the shell.
own = []
for d, _, files in os.walk(os.path.join(root, "shell")):
    for f in files:
        if f.endswith(".qml"):
            t = open(os.path.join(d, f)).read()
            if re.search(r"(containsMouse|hovered)\s*\?\s*(Theme\.raised\b|Qt\.lighter\(Theme\.raised|Qt\.rgba\(Theme\.raised)", t):
                own.append(os.path.relpath(os.path.join(d, f), root))
ok("no page or view keeps a hover of its own (" + ", ".join(own) + ")" if own else "no page or view keeps a hover of its own", not own)
ok("ToolTile: the keys' cursor is the accent's glass", "root.selected ? Theme.cursorFill" in rd("shell/components/ToolTile.qml"))

ok("ADR 0298: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0298-the-shell-answers-in-glass.md"))
   and "0298-the-shell-answers-in-glass.md" in rd("docs/adr/README.md"))

n = len(fails)
print(f"shell glass: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
