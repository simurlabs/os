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
hl = re.search(r"highlight: (?:Rectangle|Item) \{(.*?)\n                    \}", launcher, re.S)
ok("Launcher: the results' highlight is the soft glass, no raised fill, no accent ring",
   hl is not None and "Theme.cursorFill" in hl.group(1) and "Theme.raised" not in hl.group(1) and "Theme.accent" not in hl.group(1))
ok("Launcher: the highlight does not glide in from the top on a fresh list",
   "highlightMoveDuration: Theme.motionFast" not in launcher or "list.glideOn" in launcher)

# Every keyboard-lit fill in a list, grid or row is the glass, never the
# accent's opaque soft tone.
cursor_files = {
    "shell/launcher/system/SystemRow.qml": r"row\.lit \?",
    "shell/launcher/system/SysListView.qml": r"row\.chosen \?",
    "shell/launcher/fonts/FontsView.qml": r"row\.chosen \?",
    "shell/launcher/symbols/SymbolsView.qml": r"cell\.chosen \?",
    "shell/components/AppTile.qml": r"root\.selected \?",
    "shell/components/ListRow.qml": r"current \?",
    "shell/launcher/keyboard/KeyboardView.qml": r"cursor \?",
    "shell/panels/keyboard/KeyboardPage.qml": r"cursor \?",
}
for f, pat in cursor_files.items():
    t = rd(f)
    bad = re.search(pat + r"\s*Theme\.accentSoft", t)
    ok(f + ": the keys' light is the glass, not accentSoft", t != "" and bad is None and "Theme.cursorFill" in t)

# Every hover look in these lists is gated by the keys.
hover_files = ["shell/launcher/system/SystemRow.qml", "shell/launcher/system/SysListView.qml", "shell/launcher/fonts/FontsView.qml",
               "shell/launcher/symbols/SymbolsView.qml", "shell/components/AppTile.qml", "shell/components/ListRow.qml",
               "shell/launcher/clipboard/ClipboardView.qml", "shell/launcher/emoji/EmojiView.qml", "shell/launcher/install/InstallView.qml",
               "shell/launcher/keyboard/KeyboardView.qml", "shell/panels/keyboard/KeyboardPage.qml", "shell/panels/keys/KeysPage.qml",
               "shell/components/LiveTile.qml", "shell/components/ToolTile.qml", "shell/bar/Shelf.qml",
               "shell/panels/notifications/NotificationsPage.qml", "shell/panels/sound/SoundPage.qml", "shell/panels/display/DisplayPage.qml"]
for f in hover_files:
    t = rd(f)
    ungated = [l.strip() for l in t.splitlines()
               if re.search(r"^\s*color:.*\b\w+\.(containsMouse|hovered)\b", l) and not re.search(r"!(Ui|root)\.keysShown", l)]
    ok(f + ": every hover fill is gated by !Ui.keysShown", t != "" and not ungated)
    if ungated:
        print("     " + "\n     ".join(ungated[:3]))

# Greptile on #405. One shared key rule: every key handler in the shell
# calls Ui.key(event) first, so a navigation key puts the pointer's light
# out no matter which child takes it (a child that accepts a key hides it
# from every ancestor, so no ancestor can do this once).
ok("Ui.key: navigation keys hand the light to the keys, no timer",
   re.search(r"function key\(event", ui) is not None and "Qt.Key_Left" in ui and "Timer" not in ui.split("function key(")[1].split("\n    }")[0])
missing = []
for d, _, fs in os.walk(os.path.join(root, "shell")):
    if "/greeter" in d:
        continue
    for fn in fs:
        if not fn.endswith(".qml"):
            continue
        rel = os.path.relpath(os.path.join(d, fn), root)
        t = rd(rel)
        for m in re.finditer(r"Keys\.on(Pressed|LeftPressed|RightPressed|UpPressed|DownPressed|TabPressed|BacktabPressed):\s*event\s*=>\s*(\{\s*)?(\S[^\n]*)", t):
            if not m.group(3).startswith("Ui.key(event"):
                missing.append(rel + ":" + str(t[:m.start()].count("\n") + 1))
ok("every key handler in the shell calls Ui.key(event) first", not missing)
if missing:
    print("     " + "\n     ".join(missing[:8]))

# Every keyboard cursor fill shows only while the keys have the light: the
# line itself, or the property it tests, reads Ui.keysShown.
ungated = []
for d, _, fs in os.walk(os.path.join(root, "shell")):
    for fn in fs:
        if not fn.endswith(".qml") or fn == "Theme.qml":
            continue
        rel = os.path.relpath(os.path.join(d, fn), root)
        t = rd(rel)
        for i, l in enumerate(t.splitlines(), 1):
            m = re.search(r"([\w.]+)\s*\)?\s*\?\s*(Qt\.tint\([^,]+,\s*)?Theme\.(cursorFill|accentSoft)", l)
            if not m or "Ui.keysShown" in l[:m.end()]:
                continue
            name = m.group(1).split(".")[-1]
            if name not in ("chosen", "selected", "cursor", "sel", "lit", "keyed", "on", "activeFocus"):
                continue
            d_ = re.search(r"property (bool|var) " + name + r":([^\n]*)", t)
            if m.group(3) == "accentSoft" and name in ("on",):
                continue  # a current setting, not a cursor
            if name == "on" and not (d_ and re.search(r"root\.at\b|\.cur\b", d_.group(2))):
                continue
            if d_ and "Ui.keysShown" in d_.group(2):
                continue
            if name == "keyed" and "Ui.keysShown" in t:
                continue
            ungated.append(rel + ":" + str(i))
ok("every keyboard cursor fill is gated by Ui.keysShown", not ungated)
if ungated:
    print("     " + "\n     ".join(ungated[:40]))

tool = rd("shell/components/ToolTile.qml")
ok("ToolTile: the keys' tile wears the hover's glass and 1px glass edge, no accent ring",
   "1.5" not in tool and "root.selected ? Theme.cursorFill" not in tool and "root.selected || root.open ? Theme.accent" not in tool)
clip = rd("shell/launcher/clipboard/ClipboardView.qml")
ok("ClipboardView: the hover edge is gated by the keys", "row.on || rowMouse.containsMouse ? 1" not in clip)

# Every hover look (fill, edge, text, opacity, scale, visibility) on the
# menu, the panels, the shelf and their parts is gated by the keys.
scopes = ["shell/launcher", "shell/panels", "shell/components"]
loose = []
for sc in scopes:
    for d, _, fs in os.walk(os.path.join(root, sc)):
        for fn in fs:
            if not fn.endswith(".qml"):
                continue
            rel = os.path.relpath(os.path.join(d, fn), root)
            for i, l in enumerate(rd(rel).splitlines(), 1):
                if re.search(r"^\s*(color|border\.(width|color)|opacity|visible|scale)\s*:.*\b\w+\.(containsMouse|hovered)\b", l) and "keysShown" not in l:
                    loose.append(rel + ":" + str(i))
ok("every hover look in the menu, panels and components is gated by the keys", not loose)
if loose:
    print("     " + "\n     ".join(loose[:12]))
ok("Button and IconButton report real pointer moves (they also sit outside the menu)",
   all("Ui.pointerMoved" in rd("shell/components/" + f) for f in ("Button.qml", "IconButton.qml")))

# Review on #405 (round 2). A handler that moves with h/j/k/l (no Ctrl)
# hands those letters to the keys too: Ui.key(event, true). Ctrl+J/K moves
# the menu's lists, so Ui.key counts it always.
letters_missing = []
for d, _, fs in os.walk(os.path.join(root, "shell")):
    if "/greeter" in d:
        continue
    for fn in fs:
        if not fn.endswith(".qml"):
            continue
        rel = os.path.relpath(os.path.join(d, fn), root)
        t = rd(rel)
        starts = [m.start() for m in re.finditer(r"Keys\.on\w*Pressed:\s*event\s*=>", t)]
        for i, a in enumerate(starts):
            body = t[a:starts[i + 1] if i + 1 < len(starts) else len(t)]
            plain = [m for m in re.finditer(r"(\S+\s*&&\s*)?\(?\s*(?:event\.key|k) === Qt\.Key_[HJKL]\b", body) if not (m.group(1) or "").lstrip("(").startswith(("ctrl", "event.modifiers", "root.secret"))]
            if plain and rel != "shell/panels/power/PowerPage.qml" and "Ui.key(event, true)" not in body.split("\n", 3)[0] + body.split("\n", 3)[1]:
                letters_missing.append(rel + ":" + str(t[:a].count("\n") + 1))
ok("a handler that moves with h/j/k/l calls Ui.key(event, true)", not letters_missing)
if letters_missing:
    print("     " + "\n     ".join(letters_missing[:12]))
ok("Ui.key: Ctrl+J and Ctrl+K hand the light to the keys", "Qt.ControlModifier" in ui.split("function key(")[1].split("\n    }")[0])
cursor_dark = []
for d, _, fs in os.walk(os.path.join(root, "shell")):
    for fn in fs:
        if fn.endswith(".qml"):
            rel = os.path.relpath(os.path.join(d, fn), root)
            for n, line in enumerate(rd(rel).splitlines(), 1):
                if re.search(r"keysShown\)?\s*\?\s*Theme\.accentSoft", line):
                    cursor_dark.append(f"{rel}:{n}")
ok("no keyboard cursor is drawn in accentSoft (the dark band)", not cursor_dark)
if cursor_dark:
    print("     " + "\n     ".join(cursor_dark[:8]))
sym = rd("shell/launcher/symbols/SymbolsView.qml")
ok("Symbols: the chosen cell's edge is the glass edge, only with the keys",
   "border.width: (cell.chosen && Ui.keysShown) ? 1 : 0" in sym and "border.color: Theme.cursorEdge" in sym)

# Review on #405 (round 3): the keys' look keeps the background under it,
# as hover does: glass over the raised fill, never a bare 7% glass that
# drops the button's own background.
seg = rd("shell/components/Segmented.qml")
bt = rd("shell/panels/bluetooth/BluetoothPage.qml")
snd = rd("shell/panels/sound/SoundPage.qml")
ok("Segmented: keys and hover are one look over the raised fill",
   "Ui.keysShown ? Theme.cursorFill" not in seg and "Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover)" in seg and "(root.activeFocus && Ui.keysShown) || (hover.containsMouse && !Ui.keysShown)" in seg)
ok("Bluetooth cards: the keys tint the raised fill, as hover does",
   "card.selected && Ui.keysShown ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover)" in bt)
ok("Sound chips: keys and hover are one look",
   "(chip.selected && Ui.keysShown) || (hov.hovered && !Ui.keysShown) ? Qt.alpha(Theme.raised, 0.9)" in snd)

# ADR 0367 (Saman, item 4 of 2026-12-29): the bar and the panels follow the
# menu's look. No line appears on a bar cell when its icon is clicked, no
# ring marks the keys' choice anywhere; the keys' light is the pointer's
# fill, and one light at a time on the bar too.
cf = rd("shell/components/CellFace.qml")
ok("CellFace: no line and no ring: open or chosen, a cell is its fill only",
   cf != "" and "threadLine" not in cf and "ringRect" not in cf and "border." not in cf and "threaded" not in cf)
cell = rd("shell/components/BarCell.qml")
bar = rd("shell/bar/Bar.qml")
tray = rd("shell/bar/Tray.qml")
ok("BarCell: its hover is gated by the keys and its moves hand the light back",
   re.search(r"readonly property bool hovered: visible && \(\(hover\.hovered && !Ui\.keysShown\)", cell) is not None
   and "Ui.pointerMoved(hover.point.scenePosition)" in cell)
ok("BarCell: bar mode's choice shows only while the keys have the light",
   "focused: Ui.barMode && root.selected && Ui.keysShown" in cell)
ok("the launcher cell, the tray and the workspaces: hover gated by the keys, moves reported",
   all("CellFace" in t for t in (bar, tray))
   and not [l for l in (bar + tray).splitlines() if re.search(r"^\s*hovered: \w+\.hovered\s*$", l)]
   and "Ui.pointerMoved(launchHover.point.scenePosition)" in bar and "Ui.pointerMoved(trayHover.point.scenePosition)" in tray
   and "wsHover.hovered && !Ui.keysShown" in bar)
fr = rd("shell/components/FocusRing.qml")
ok("FocusRing: the keys' light is the pointer's soft fill, never an accent ring",
   fr != "" and "border" not in fr and "Theme.cursorFill" in fr and "Ui.keysShown" in fr)
# Greptile on #427: a negative z draws a child under its parent's own fill,
# so a filled Button hid it. The fill stays in the stacking order and each
# control declares it before its content: over the control's background,
# under its words and icons.
ok("FocusRing keeps the normal stacking order (no z of its own)", re.search(r"^\s*z\s*:", fr, re.M) is None)
under = []
for f in ("shell/components/Button.qml", "shell/components/IconButton.qml", "shell/components/ListRow.qml", "shell/components/Toggle.qml"):
    t = rd(f)
    first = re.search(r"\n    (Row|Label|Icon|Text|Rectangle|Loader|Column|Item)\s*\{", t)
    if "FocusRing {}" not in t or (first and t.index("FocusRing {}") > first.start()):
        under.append(f)
ok("every control draws FocusRing before its content (over its fill, under its words)", not under)
if under:
    print("     " + "\n     ".join(under))
btp = rd("shell/panels/bluetooth/BluetoothPage.qml")
ok("Bluetooth cards: the keys' card wears no accent edge (its fill says it)",
   "card.selected ? Theme.accent" not in btp and "card.selected || card.armed ? 1.5" not in btp)
kpp = rd("shell/panels/keys/KeysPage.qml")
ok("Keys panel: the keys' row is the soft fill, no dark band and no accent ring",
   "border.color: on ? Theme.accent" not in kpp and "on ? Theme.accentSoft" not in kpp)
toasts = rd("shell/bar/Toasts.qml")
ok("Toasts: the pointer lights a card with a soft fill, never an accent line",
   "card.pointed ? Theme.accent" not in toasts)
lr = rd("shell/components/ListRow.qml")
ok("ListRow reports real pointer moves (a click must hand the light back)", "Ui.pointerMoved" in lr)
hinted = []
for d, _, fs in os.walk(os.path.join(root, "shell")):
    for fn in fs:
        if fn.endswith(".qml") and "KeyHints" in rd(os.path.relpath(os.path.join(d, fn), root)):
            hinted.append(os.path.relpath(os.path.join(d, fn), root))
ok("no panel has a key-hint footer, and the footer is gone (Saman: every page, ADR 0340, 0367)",
   not hinted and "KeyHints.qml" not in os.listdir(os.path.join(root, "shell", "components")))
if hinted:
    print("     " + "\n     ".join(hinted[:12]))

print(f"\n{passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
