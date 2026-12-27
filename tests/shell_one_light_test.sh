#!/usr/bin/env bash
# ADR 0346: one light at a time. The pointer and the keys share one switch,
# Ui.keysShown: any key that moves sets it, a real pointer move (the
# pointer's place in the window changing, not content sliding under a
# still pointer) clears it. Every hover look is gated by !Ui.keysShown, so
# a row the mouse left lit goes dark the moment a key moves. The keys'
# light is the pointer's light: the same soft glass (Theme.cursorFill is
# Theme.glassHover), never the accent's opaque soft tone, which drew a dark
# band, nor a ring.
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

ui = rd("shell/services/Ui.qml")
theme = rd("shell/services/Theme.qml")
feel = rd("shell/components/Feel.qml")
glass = rd("shell/components/GlideGlass.qml")
watch = rd("shell/components/PointerWatch.qml")
launcher = rd("shell/launcher/Launcher.qml")

ok("Ui: a real pointer move clears the keys (pointerMoved compares the window place)",
   "function pointerMoved(" in ui and "keysShown = false" in ui and "lastPointer" in ui)
ok("PointerWatch: a HoverHandler over the card reporting scenePosition, taking nothing",
   "HoverHandler" in watch and "point.scenePosition" in watch and "Ui.pointerMoved" in watch and "MouseArea" not in watch)
ok("the menu card, the panel card and the shelf carry a PointerWatch",
   "PointerWatch" in launcher and "PointerWatch" in rd("shell/panels/Panel.qml") and "PointerWatch" in rd("shell/bar/Shelf.qml"))
ok("Feel: a row reports its own real pointer moves too", "Ui.pointerMoved(hover.point.scenePosition)" in feel)
ok("Feel: the pointer's glass is gated by the keys", re.search(r"readonly property bool lit: hovered && !armed && !list && !Ui\.keysShown", feel) is not None)
ok("GlideGlass: the list's one glass goes when a key moves", "!Ui.keysShown" in glass)
ok("Theme: the keys' cursor is the pointer's glass (fill and edge)",
   "readonly property color cursorFill: glassHover" in theme and "readonly property color cursorEdge: glassEdge" in theme)
ok("Feel: the selected row wears the hover glass and its sheen, only while the keys have the light",
   "root.keyed ? Theme.cursorFill" in feel and "(root.lit || root.keyed)" in feel and "readonly property bool keyed: (selected && Ui.keysShown)" in feel)
ok("Shelf: the chosen tool wears no ring", "border.width: slot.chosen ? 2" not in rd("shell/bar/Shelf.qml"))
hl = re.search(r"highlight: Rectangle \{(.*?)\n                    \}", launcher, re.S)
ok("Launcher: the results' highlight is the soft glass, no raised fill, no accent ring",
   hl is not None and "Theme.cursorFill" in hl.group(1) and "Theme.raised" not in hl.group(1) and "Theme.accent" not in hl.group(1))
ok("Launcher: the highlight does not glide in from the top on a fresh list",
   "highlightMoveDuration: Theme.motionFast" not in launcher or "list.glideOn" in launcher)

# Every keyboard-lit fill in a list, grid or row is the glass, never the
# accent's opaque soft tone.
cursor_files = {
    "shell/launcher/SystemRow.qml": r"row\.lit \?",
    "shell/launcher/SysListView.qml": r"row\.chosen \?",
    "shell/launcher/FontsView.qml": r"row\.chosen \?",
    "shell/launcher/SymbolsView.qml": r"cell\.chosen \?",
    "shell/components/AppTile.qml": r"root\.selected \?",
    "shell/components/ListRow.qml": r"current \?",
    "shell/launcher/KeyboardView.qml": r"cursor \?",
    "shell/panels/pages/KeyboardPage.qml": r"cursor \?",
}
for f, pat in cursor_files.items():
    t = rd(f)
    bad = re.search(pat + r"\s*Theme\.accentSoft", t)
    ok(f + ": the keys' light is the glass, not accentSoft", t != "" and bad is None and "Theme.cursorFill" in t)

# Every hover look in these lists is gated by the keys.
hover_files = ["shell/launcher/SystemRow.qml", "shell/launcher/SysListView.qml", "shell/launcher/FontsView.qml",
               "shell/launcher/SymbolsView.qml", "shell/components/AppTile.qml", "shell/components/ListRow.qml",
               "shell/launcher/ClipboardView.qml", "shell/launcher/EmojiView.qml", "shell/launcher/InstallView.qml",
               "shell/launcher/KeyboardView.qml", "shell/panels/pages/KeyboardPage.qml", "shell/panels/pages/KeysPage.qml",
               "shell/components/LiveTile.qml", "shell/components/ToolTile.qml", "shell/bar/Shelf.qml",
               "shell/panels/pages/NotificationsPage.qml", "shell/panels/pages/SoundPage.qml", "shell/panels/pages/DisplayPage.qml"]
for f in hover_files:
    t = rd(f)
    ungated = [l.strip() for l in t.splitlines()
               if re.search(r"^\s*color:.*\b\w+\.(containsMouse|hovered)\b", l) and not re.search(r"!(Ui|root)\.keysShown", l)]
    ok(f + ": every hover fill is gated by !Ui.keysShown", t != "" and not ungated)
    if ungated:
        print("     " + "\n     ".join(ungated[:3]))

print(f"\n{passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
