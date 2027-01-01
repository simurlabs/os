#!/usr/bin/env bash
# A closed room holds nothing (ADR 0410):
#  - the row of cards (the Themes room and the wallpaper changer, ADR 0404,
#    0405) decodes its pictures only while it is on the screen, so a room
#    opened once and closed keeps no picture in memory;
#  - the wallpaper changer's window is made when it opens and let go when
#    it closes, on the screen in use only, so the desktop at rest carries
#    no full-screen surface for it, in the shell or in the compositor;
#  - made at its opening, it still opens on the picture in use, says its
#    first frame to the speed test (PerfProbe armed from the start), and a
#    picture tried is put back however it closes, since the window that
#    tried it is gone.
#
#   tests/closed_rooms_hold_nothing_test.sh
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

python3 - "$ROOT" <<'PY'
import re, sys, os
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name)

row = rd("shell/components/CardRow.qml")
ok("a card keeps its picture only while the row is on the screen",
   "readonly property bool keepsPicture: row.visible && (pos >= 0 ? nearAt(pos) : holding)" in row)
ok("  ... and the picture is let go with it (the source follows keepsPicture)",
   "source: card.keepsPicture && path !== \"\" ? \"file://\" + path : \"\"" in row)

shell = rd("shell/shell.qml")
m = re.search(r"Variants \{\s*model: shellRoot\.rest \? Quickshell\.screens : \[\]\s*Scope \{\s*id: wallpaperScreen\s*required property var modelData\s*LazyLoader \{\s*active: Ui\.wallpapersOpen && Ui\.onScreen\(wallpaperScreen\.modelData\)\s*WallpaperRoom \{\s*modelData: wallpaperScreen\.modelData\s*\}", shell)
ok("the wallpaper changer is made only while it is open, on the screen in use", m is not None)
ok("  ... and never made for every screen at rest", re.search(r"Variants \{\s*model:[^\n]*\n\s*WallpaperRoom \{\}", shell) is None)

ui = rd("shell/services/Ui.qml")
ok("Ui says which screen is in use, the way the rooms read it",
   re.search(r"function onScreen\(screen\) \{\s*const m = Hyprland\.focusedMonitor;\s*return !m \|\| !screen \|\| m\.name === screen\.name;\s*\}", ui) is not None)
ok("a picture tried is put back however the changer closes",
   re.search(r"onWallpapersOpenChanged: \{\s*if \(!root\.wallpapersOpen\)\s*root\.wallpaperTried = \"\";\s*\}", ui) is not None)

room = rd("shell/launcher/appearance/WallpaperRoom.qml")
ok("the changer reads its screen through Ui", "readonly property bool onThisScreen: Ui.onScreen(modelData)" in room)
ok("made open, it opens as if it had just been opened",
   re.search(r"Component\.onCompleted: \{\s*if \(open\)\s*win\.arrive_\(\);\s*\}", room) is not None
   and re.search(r"onOpenChanged: \{\s*if \(open\)\s*win\.arrive_\(\);", room) is not None
   and "stage.begin(win.inUse);" in room)

probe = rd("shell/components/PerfProbe.qml")
ok("a probe armed from its making still says its first frame",
   re.search(r"Component\.onCompleted: waiting = armed && on", probe) is not None)

ok("ADR 0410 is written and indexed",
   rd("docs/adr/0410-a-closed-room-holds-nothing.md") != ""
   and "[0410](0410-a-closed-room-holds-nothing.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so under Unreleased", "ADR 0410" in rd("CHANGELOG.md").split("## [", 2)[1] if rd("CHANGELOG.md").count("## [") >= 2 else False)
print(f"closed rooms: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
