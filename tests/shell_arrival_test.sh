#!/usr/bin/env bash
# ADR 0301: a panel's page arrives in layers. One component (Arrival) in
# the panel, used by every page with no work of its own: the column's
# visible sections rise 8 px and fade in, 18 ms apart, each in 96 ms, all
# within 150 ms (3 gaps at most); render-thread animators only; nothing
# with reduced motion; the page waits one laid-out frame unseen; a section
# with its own opacity is left alone; opening again finishes the last one.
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
fails, passed = [], [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond: passed[0] += 1
    else: fails.append(name)
a = rd("shell/components/Arrival.qml")
panel = rd("shell/panels/Panel.qml")
num = lambda k: int(re.search(r"readonly property int " + k + r": (\d+)", a).group(1)) if re.search(r"readonly property int " + k + r": (\d+)", a) else -1
length = int(re.search(r"Theme\.reducedMotion \? 0 : (\d+)", a).group(1)) if re.search(r"Theme\.reducedMotion \? 0 : (\d+)", a) else -1
ok("Arrival: rises 8 px, 18 ms apart", num("rise") == 8 and num("stagger") == 18)
ok("Arrival: the whole arrival ends within 150 ms", num("staggered") >= 0 and num("staggered") * num("stagger") + length <= 150 and length > 0)
ok("Arrival: render-thread animators only", "OpacityAnimator {" in a and "YAnimator {" in a and "NumberAnimation" not in a and "Behavior on" not in a)
ok("Arrival: nothing with reduced motion", "if (!item || Theme.reducedMotion)" in a)
ok("Arrival: waits one laid-out frame unseen", "item.opacity = 0;" in a and "function onFrameSwapped()" in a and "item.opacity = 1;" in a)
ok("Arrival: only visible sections, and none with an opacity of their own", "c.visible && c.height > 0 && c.opacity === 1" in a)
ok("Arrival: no objects made per open (a fixed set of steps)", "createObject" not in a and a.count("    Step {") == 8)
ok("Arrival: opening again finishes the last arrival", "run.complete();" in a and "stop();" in a)
ok("Panel: every page arrives through one Arrival", "arrival.play(item);" in panel and panel.count("Arrival {") == 1)
ok("Pages do no arrival work of their own", not any("Arrival" in rd("shell/panels/pages/" + f) for f in os.listdir(os.path.join(root, "shell/panels/pages"))))
ok("ADR 0301 written and indexed", os.path.exists(os.path.join(root, "docs/adr/0301-a-page-arrives-in-layers.md")) and "0301-a-page-arrives-in-layers.md" in rd("docs/adr/README.md"))
print(f"shell arrival: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
