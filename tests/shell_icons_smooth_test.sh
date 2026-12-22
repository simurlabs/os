#!/usr/bin/env bash
# Icons are drawn smooth (ADR 0262), read from the files: every Shape in the
# shell takes the curve renderer, which antialiases at the screen's own
# pixels, and keeps the default renderer only under a software scene graph,
# where the curve renderer drew nothing (ADR 0187). A Shape left on the
# default renderer on the GPU draws stair-stepped edges (Saman's Acer
# Nitro 5, 2026-12-22).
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

GUARD = "preferredRendererType: GraphicsInfo.api === GraphicsInfo.Software ? Shape.GeometryRenderer : Shape.CurveRenderer"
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
    ok(rel + ": every Shape takes the curve renderer, the default only in software", text.count(GUARD) == n)
for rel in shapes:
    text = open(os.path.join(root, rel)).read()
    bare = re.findall(r"preferredRendererType:\s*Shape\.CurveRenderer", text)
    ok(rel + ": never the curve renderer alone (it draws nothing in software)", not bare)

ok("the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0262-icons-are-drawn-smooth.md")) and "0262-icons-are-drawn-smooth.md" in open(os.path.join(root, "docs/adr/README.md")).read())

print("shell icons smooth: %d passed, %d failed" % (passed[0], len(fails)))
sys.exit(1 if fails else 0)
PY
