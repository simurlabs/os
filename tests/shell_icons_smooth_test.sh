#!/usr/bin/env bash
# Icons are drawn, and drawn smooth (ADR 0262, ADR 0267), read from the
# files: every Shape in the shell takes the geometry renderer, the one that
# drew on every machine, and every icon is drawn into its own layer with 4x
# multisampling on the GPU (none under a software scene graph, where QPainter
# antialiases). The curve renderer is never used: on Saman's Acer Nitro 5
# (Intel UHD, 2026-12-23) it left the Display and Simurgh icons blank.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

GUARD = "preferredRendererType: Shape.GeometryRenderer"
LAYER = ["layer.enabled: GraphicsInfo.api !== GraphicsInfo.Software", "layer.samples: 4"]
# ADR 0281: the layer is one texel per screen pixel, read without smoothing,
# and the icon's size is whole screen pixels, so a fractional scale (1.25)
# does not resample it soft.
SHARP = ['source: "WindowRatio.qml"',
         "readonly property real dpr: windowRatio.item && windowRatio.item.ratio > 0 ? windowRatio.item.ratio : (Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1)",
         "layer.textureSize: Qt.size(Math.round(width * dpr), Math.round(height * dpr))",
         "layer.smooth: Math.abs(root.sceneScale - 1) > 0.001",
         "s *= p.scale;"]
# A Shape with no edge to smooth: a soft radial light fading to nothing.
NO_EDGE = {"shell/components/Light.qml"}

shapes = {}
for d, _, files in os.walk(os.path.join(root, "shell")):
    for f in files:
        if f.endswith(".qml"):
            p = os.path.join(d, f)
            rel = os.path.relpath(p, root)
            n = len(re.findall(r"^\s*Shape\s*\{", open(p).read(), re.M))
            if n:
                shapes[rel] = n

ok("the shell draws icons with Shape", "shell/components/Icon.qml" in shapes)
for must in ["shell/components/Icon.qml", "shell/components/WifiIcon.qml", "shell/components/SimurghMark.qml"]:
    ok(must + " is among the Shapes", must in shapes)
for rel, n in sorted(shapes.items()):
    text = open(os.path.join(root, rel)).read()
    if rel in NO_EDGE:
        ok(rel + " has no edge to smooth (a radial light)", "RadialGradient" in text)
        continue
    ok(rel + ": every Shape takes the geometry renderer", text.count(GUARD) == n)
    ok(rel + ": drawn into a 4x multisampled layer on the GPU, none in software", all(l in text for l in LAYER))
    ok(rel + ": ADR 0281: the layer is the window's pixels, read texel for texel unless a parent scales it, sized in whole pixels", all(l in text for l in SHARP) and "layer.smooth: true" not in text and "import Quickshell" not in text and re.search(r"implicitHeight: Math\.round\([^\n]*\* dpr\) / dpr", text) is not None)
for rel in shapes:
    text = open(os.path.join(root, rel)).read()
    ok(rel + ": never the curve renderer (it left icons blank on a real GPU)", "CurveRenderer" not in text)

ratio = open(os.path.join(root, "shell/components/WindowRatio.qml")).read()
ok("ADR 0281: the window's own ratio comes from Quickshell in one small file the icons load by name", "QsWindow.window.devicePixelRatio" in ratio)
ok("the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0267-icons-are-drawn-on-every-gpu.md")) and "0267-icons-are-drawn-on-every-gpu.md" in open(os.path.join(root, "docs/adr/README.md")).read())

print("shell icons smooth: %d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
