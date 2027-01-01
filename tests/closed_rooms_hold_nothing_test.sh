#!/usr/bin/env bash
# A closed room holds no picture it will not draw first (ADR 0410, 0412):
# the row of cards (the Themes room and the wallpaper changer, ADR 0404,
# 0405) keeps, closed, only the chosen card's picture and a small copy of
# each other card on the screen; the rest are let go. The behaviour itself is tested in the real CardRow by
# tests/theme_switcher_keys_test.sh (test_10); here, the wiring and the
# record. Both rooms stay made once per screen and only shown, in one
# window (ADR 0410 says why the changer is not made on open, ADR 0413 why
# they share it).
#
#   tests/closed_rooms_hold_nothing_test.sh
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)

python3 - "$ROOT" <<'PY'
import sys, os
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
ok("a closed row keeps the chosen card's picture, and the others' only until their copies are ready (ADR 0412)",
   "readonly property bool keepsPicture: row.visible ? (pos >= 0 ? nearAt(pos) : holding) : pos >= 0 && (d === 0 || (wantsGlimpse && !glimpse.current && picture.status !== Image.Null))" in row)
ok("  ... and the picture is let go with it (the source follows keepsPicture)",
   "source: card.keepsPicture && path !== \"\" ? \"file://\" + path : \"\"" in row)

for room in ("ThemeRoom", "WallpaperRoom"):
    ok(room + ": closed, its row rests on the one in use (ADR 0412)",
       "restKey: room.inUse" in rd(f"shell/launcher/appearance/{room}.qml"))
stage = rd("shell/components/PickerStage.qml")
ok("a hidden stage seats its row on restKey, and again when it changes",
   "onVisibleChanged: rest()" in stage and "onRestKeyChanged: rest()" in stage
   and "if (!stage.visible && stage.restKey !== \"\")" in stage)
ok("closed, a small copy of each other card on the screen, made only while closed",
   "Cards.onScreen(d, row.cardWidth, row.gap, row.width)" in row and "when: !row.visible" in row
   and "restoreMode: Binding.RestoreNone" in row)
ok("opening draws every card on the screen with a picture first (Greptile on #506)",
   "row.drawNow();" in stage and "glimpse.asynchronous = false;" in row and "function whole()" in row)
ok("ADR 0412 is written and indexed",
   rd("docs/adr/0412-a-room-opens-with-its-pictures.md") != ""
   and "[0412](0412-a-room-opens-with-its-pictures.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so under Unreleased", "ADR 0412" in rd("CHANGELOG.md").split("## [", 2)[1] if rd("CHANGELOG.md").count("## [") >= 2 else False)
ok("ADR 0410 is written and indexed",
   rd("docs/adr/0410-a-closed-room-holds-nothing.md") != ""
   and "[0410](0410-a-closed-room-holds-nothing.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so under Unreleased", "ADR 0410" in rd("CHANGELOG.md").split("## [", 2)[1] if rd("CHANGELOG.md").count("## [") >= 2 else False)
print(f"closed rooms: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
