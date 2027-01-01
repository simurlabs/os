#!/usr/bin/env bash
# The Themes room and the wallpaper changer share one window per screen
# (ADR 0413): a clean A/B of main against main with the changer made on
# open (run 53099820825, 7 warm boots a side) measured the changer's own
# window at 20 MB of the shell's idle memory and 38 MB of the machine's,
# beyond noise. Made on open it cost its first frame (93 ms against 41,
# ADR 0410), so instead the two rooms are two parts of one window that is
# made once and only shown: at rest there is one surface, not two, and
# opening either room makes nothing. Each room keeps its own veil, row,
# keys and probe; what a closed room keeps for its next first frame is
# unchanged (ADR 0412).
#
#   tests/rooms_one_window_test.sh
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
def n(s):
    return re.sub(r"\s+", " ", s)
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name)

shell = n(rd("shell/shell.qml"))
win = n(rd("shell/launcher/appearance/PickerRooms.qml"))
themes = n(rd("shell/launcher/appearance/ThemeRoom.qml"))
walls = n(rd("shell/launcher/appearance/WallpaperRoom.qml"))

ok("shell.qml makes the rooms' window once on every screen, with the rest",
   re.search(r"Variants \{ model: shellRoot\.rest \? Quickshell\.screens : \[\] PickerRooms \{\} \}", shell) is not None)
ok("  ... and neither room as a window of its own",
   "ThemeRoom {}" not in shell and "WallpaperRoom {}" not in shell)

ok("the window is a layer surface, made once and only shown",
   win.startswith("import") and " PanelWindow { id: win" in win and "visible: true" in win)
ok("  ... open while either room is open on this screen",
   "readonly property bool open: (Ui.themesOpen || Ui.wallpapersOpen) && onThisScreen" in win)
ok("  ... closed, it is clear, under every window and takes no keys",
   "mask: open ? null : closedMask" in win
   and "WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background" in win
   and "WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None" in win)
ok("  ... it holds both rooms, each open only with its own flag",
   re.search(r"ThemeRoom \{ anchors\.fill: parent open: Ui\.themesOpen && win\.onThisScreen \}", win) is not None
   and re.search(r"WallpaperRoom \{ anchors\.fill: parent open: Ui\.wallpapersOpen && win\.onThisScreen \}", win) is not None)

for name, s in (("ThemeRoom", themes), ("WallpaperRoom", walls)):
    ok(name + " is a part of the window, not a window",
       " Item { id: room" in s and "PanelWindow" not in s and "WlrLayershell" not in s)
    ok(name + ": told whether it is open; it shows nothing closed",
       "property bool open: false" in s and "visible: room.open" in s)
    ok(name + ": its probe times its own opening", "armed: room.open" in s)

ok("ADR 0413 is written and indexed",
   rd("docs/adr/0413-one-window-for-the-themes-room-and-the-wallpaper-changer.md") != ""
   and "[0413](0413-one-window-for-the-themes-room-and-the-wallpaper-changer.md)" in rd("docs/adr/README.md"))
cl = rd("CHANGELOG.md")
ok("CHANGELOG says so under Unreleased", cl.count("## [") >= 2 and "ADR 0413" in cl.split("## [", 2)[1])
print(f"rooms in one window: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
