#!/usr/bin/env bash
# A closed room holds no picture (ADR 0410): the row of cards (the Themes
# room and the wallpaper changer, ADR 0404, 0405) decodes its pictures
# only while it is on the screen, so a room opened once and closed keeps
# none in memory. The behaviour itself is tested in the real CardRow by
# tests/theme_switcher_keys_test.sh (test_10); here, the wiring and the
# record. Both rooms stay made once per screen and only shown (ADR 0410
# says why the changer is not made on open).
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
ok("a card keeps its picture only while the row is on the screen",
   "readonly property bool keepsPicture: row.visible && (pos >= 0 ? nearAt(pos) : holding)" in row)
ok("  ... and the picture is let go with it (the source follows keepsPicture)",
   "source: card.keepsPicture && path !== \"\" ? \"file://\" + path : \"\"" in row)

ok("ADR 0410 is written and indexed",
   rd("docs/adr/0410-a-closed-room-holds-nothing.md") != ""
   and "[0410](0410-a-closed-room-holds-nothing.md)" in rd("docs/adr/README.md"))
ok("CHANGELOG says so under Unreleased", "ADR 0410" in rd("CHANGELOG.md").split("## [", 2)[1] if rd("CHANGELOG.md").count("## [") >= 2 else False)
print(f"closed rooms: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
