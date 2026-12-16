#!/usr/bin/env bash
# The Sound panel (ADR 0198), read from the files themselves:
#  - one plain row for the speakers, one for the microphone, one for every
#    app playing (playback streams only, never an app recording), each a
#    name, a level and a clear bar with a knob;
#  - the speakers and apps go to 150 percent past a line at 100, the
#    microphone to 100;
#  - Up and Down pick a row, Left and Right set it by 5 (Shift by 1),
#    1 to 9 and 0 jump, M mutes; a click on the bar sets it;
#  - the row last chosen keeps the keyboard when apps come and go;
#  - the device list shows only when there is a choice;
#  - key hints grow with their lines instead of covering the rows above.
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

page = rd("shell/panels/pages/SoundPage.qml")
col = rd("shell/components/VolumeRow.qml")
hints = rd("shell/components/KeyHints.qml")

ok("a plain row per sound", "VolumeRow {" in page and "model: root.channels" in page and "MixerColumn" not in page)
ok("the bar is clearly visible (6 px)", "height: 6" in col)
ok("a knob shows where the level stands", "id: knob" in col)
ok("the speakers are a column, up to 150%", '"Speakers", "volume", 150' in page)
ok("the microphone is a column, up to 100%", '"Microphone", "mic", 100' in page)
ok("every app playing is a row, up to 150%", re.search(r'for \(const a of root\.apps\) out\.push\(\[a, root\.appName\(a\), "music", 150', page) is not None)
ok("apps are playback streams only", "n.isStream && n.isSink && n.audio" in page)
ok("an app is named by its application name", '"application.name"' in page)
ok("the column's top is its own maximum", "property int max: 100" in col and "Math.min(root.max" in col and "max: modelData[3]" in page)
ok("louder than the source is drawn as a warning, past a mark at 100", "root.value > 100" in col and "Theme.warning" in col and "visible: root.max > 100" in col)
ok("Left and Right by 5, Shift by 1", "Qt.ShiftModifier) ? 1 : 5" in col and "Qt.Key_Right" in col and "Qt.Key_Left" in col)
ok("1 to 9 and 0 jump", "Qt.Key_1 && k <= Qt.Key_9" in col and "Qt.Key_0) { set(100)" in col)
ok("M mutes", "Qt.Key_M) { root.muteToggled()" in col)
ok("the device in use has a check, no filled band", "inUse" in page and "current:" not in page)
ok("moving a muted column unmutes it", "node.audio.muted = false; node.audio.volume = v / 100" in page)
ok("the column last chosen keeps the keyboard", "onItemAdded" in page and "root.at = index" in page and "!root.focusInside()" in page)
ok("devices only when there is a choice", "root.sinks.length + root.sources.length > 2 ? root.sinks.concat(root.sources) : []" in page)
ok("key hints are as tall as their lines", "implicitHeight: flow.implicitHeight" in hints and "anchors.bottom: parent.bottom" not in hints)

n = len(fails)
print(f"shell sound: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
