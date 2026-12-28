#!/usr/bin/env bash
# ADR 0301: a panel's page arrives in layers. One component (Arrival) in
# the panel, used by every page with no work of its own: the column's
# visible sections rise 8 px and fade in, 18 ms apart, each in 96 ms, all
# within 150 ms (3 gaps at most); render-thread animators only; nothing
# with reduced motion; the page waits one laid-out frame unseen; a section
# with its own opacity keeps it (a Binding holds, then gives it back); opening again finishes the last one.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import glob, os, re, sys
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
ok("Arrival: the fade is a render-thread animator; the rise a Translate, never the section's y", "OpacityAnimator {" in a and "YAnimator" not in a and "Translate {}" in a and "Behavior on" not in a and "item.y" not in a)
ok("Arrival: nothing with reduced motion", "if (!item || Theme.reducedMotion)" in a)
ok("Arrival: waits one laid-out frame unseen", "item.opacity = 0;" in a and "function onFrameSwapped()" in a and "item.opacity = 1;" in a)
ok("Arrival: only visible sections that are not hidden", "c.visible && c.height > 0 && c.opacity > 0" in a)
ok("Arrival: a section's own opacity is held by a Binding that gives it back, never assigned", "restoreMode: Binding.RestoreBindingOrValue" in a and "item.opacity = 0;" in a and not re.search(r"(part|c)\.opacity = ", a) and "to: step.goal" in a)
ok("Arrival: a page in a scroll container names its sections (Display, About)", "function sectionsOf(item)" in a and "sectionsOf(item)" in a.split("function begin()")[1]
   and "readonly property Item arrivalSections: col" in rd("shell/panels/display/DisplayPage.qml")
   and "readonly property var arrivalSections: [head].concat(" in rd("shell/panels/about/AboutPage.qml"))
ok("Arrival: nothing deeper than the page's own column is searched (a list inside never stands in)", "contentItem" not in a and "depth" not in a)
ok("Arrival: a muted Sound row keeps its own opacity binding", 'opacity: kind === "app" && muted ? 0.55 : 1' in rd("shell/panels/sound/SoundPage.qml"))
ok("Arrival: a step for every section, made once and only grown (none appears before an earlier one)", "createObject" not in a and "delegate: Step {}" in a and "if (slots.count < parts.length)" in a and "steps.length" not in a)
ok("Arrival: the sections a page names come first", "const named = item.arrivalSections;" in a)
ok("Arrival: opening again finishes the last arrival", "run.complete();" in a and "stop();" in a)
ok("Panel: every page arrives through one Arrival", "arrival.play(item);" in panel and panel.count("Arrival {") == 1)
ok("Pages do no arrival work of their own", not any("Arrival" in rd(os.path.relpath(f, root)) for f in glob.glob(os.path.join(root, "shell/panels/*/*.qml"))))
ok("ADR 0301 written and indexed", os.path.exists(os.path.join(root, "docs/adr/0301-a-page-arrives-in-layers.md")) and "0301-a-page-arrives-in-layers.md" in rd("docs/adr/README.md"))
print(f"shell arrival: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
