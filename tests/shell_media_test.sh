#!/usr/bin/env bash
# The Media panel, quiet and whole (ADR 0209), read from the files.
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

mp = rd("shell/panels/pages/MediaPage.qml")
ms = rd("shell/services/Media.qml")
ok("Media page exists", mp != "")
ok("opens with one large summary line", "id: summary" in mp and "24 * Appearance.textScale" in mp)
ok("the summary says playing, paused or nothing playing", all(w in mp for w in ['"Playing"', '"Paused"', '"Nothing playing"']))
ok("the line under it names the player", "Media.appName" in mp and "function appName" not in mp and "readonly property string appName" in ms)
ok("each key is answered on the summary", "summary.say(" in mp and "interval: 1800" in mp)
ok("the cover is large and square", re.search(r"Layout\.preferredWidth: 120\s*Layout\.preferredHeight: 120", mp) is not None)
ok("no album or player line beside the cover", "trackAlbum" not in mp and "root.p.identity; small" not in mp)
ok("the position eases, never jumps", "Behavior on width" in mp and "reducedMotion" in mp)
ok("Shift+arrows seek ten seconds where the player can", "Qt.ShiftModifier" in mp and "Media.seek(" in mp and "function seek(" in ms and "canSeek" in ms)
ok("keys at the foot follow what the player can do", "hints: root.hints" in mp and '"Seek"' in mp)
ok("the play button wears the Feel fill, not a ring", "FocusRing" not in mp and "Feel {" in mp)
ok("an empty panel says what to do", "Play music or a video in any app" in mp)
ok("keeps the keyboard when the player changes", "onActiveFocusItemChanged" in mp and "Qt.callLater" in mp and "KeyNavigation" not in mp)
ok("colours are Theme tokens only", not re.search(r'"#[0-9a-fA-F]{3,8}"', mp))
print(f"shell media: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
