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
# ADR 0213 (changed expectations marked): where the sound plays first, in
# large type, with the level and apps playing under it; who listens to the
# microphone; devices to play on and listen with as chips; the output named
# for what it is, with its live level; T tests the microphone; each app
# with its own icon and what it plays.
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
# changed (ADR 0213): the output is named for what it is
ok("the output is a row, up to 150%, named for what it is", "Sound.outputTitle(root.outKind), Sound.iconOf(root.outKind), 150" in page)
ok("the microphone is a column, up to 100%", '"Microphone", "mic", 100' in page)
ok("every app playing is a row, up to 150%", re.search(r'out\.push\(\[a, root\.appName\(a\), "music", 150', page) is not None and "for (const a of root.apps)" in page)
ok("apps are playback streams only", "n.isStream && n.isSink && n.audio" in page)
ok("an app is named by its application name", '"application.name"' in page)
ok("the column's top is its own maximum", "property int max: 100" in col and "Math.min(root.max" in col and "max: modelData[3]" in page)
ok("louder than the source is drawn as a warning, past a mark at 100", "root.value > 100" in col and "Theme.warning" in col and "visible: root.max > 100" in col)
ok("Left and Right by 5, Shift by 1", "Qt.ShiftModifier) ? 1 : 5" in col and "Qt.Key_Right" in col and "Qt.Key_Left" in col)
ok("1 to 9 and 0 jump", "Qt.Key_1 && k <= Qt.Key_9" in col and "Qt.Key_0) { set(100)" in col)
ok("M mutes", "Qt.Key_M) { root.muteToggled()" in col)
# changed (ADR 0213): the device in use is a chip with the accent edge
# changed (ADR 0288): the device in use is the panels' accent pill.
ok("ADR 0288 (#342 review): the keyboard shows on the device in use too: a ring outside the pill", "id: focusRing" in page and "visible: chip.selected && chip.inUse" in page and "anchors.margins: -3" in page)
ok("ADR 0288: the device in use is the accent pill", "visible: chip.inUse" in page and "Gradient.Horizontal" in page and "color: chip.inUse ? Theme.base" in page)
ok("moving a muted column unmutes it", "node.audio.muted = false; node.audio.volume = v / 100" in page)
ok("the column last chosen keeps the keyboard", "onItemAdded" in page and "root.at = index" in page and "!root.focusInside()" in page)
# changed (ADR 0213): outputs and inputs each show when they offer a choice
ok("devices only when there is a choice", "visible: root.sinks.length > 1" in page and "visible: root.sources.length > 1" in page)
snd = rd("shell/services/Sound.js")
# changed (ADR 0288): the level is the answer, large; where it plays is the pill in use.
ok("ADR 0288: the level, large; no title from the bar; no summary line", "40 * Appearance.textScale" in page and "Math.round(root.sink.audio.volume * 100)" in page and "visible: showBack" in page and "22 * Appearance.textScale" not in page)
ok("ADR 0288: the sound as a live wave, only while the panel is open", "Sound.pushWave(root.wave" in page and "Sound.waveLevel(outPeak.peak)" in page and "running: root.visible && root.sink !== null" in page and "interval: 50" in page and "arcTo(" in page)
ok("ADR 0288 (#344 review): choosing another output starts the wave afresh", "onSinkChanged: root.wave = []" in page)
ok("ADR 0288: the wave lies flat while muted", "off ? 0 : lv[i]" in page and "property bool off: hero.muted" in page)
ok("ADR 0288: no key hints row; the keys still work", "KeyHints" not in page and "root.testMic()" in page)
ok("ADR 0213: under it the level and the apps, or Muted", "Sound.summary(root.sink.audio.volume, root.sink.audio.muted, root.apps.length)" in page and "Muted. M turns it back on." in snd)
ok("ADR 0213: who listens to the microphone is said", "PwNodeLinkTracker" in page and "Sound.micUsers(" in page and "Microphone in use by" in snd)
ok("ADR 0213: devices are chips: Plays on, Listens with", "component DeviceChips" in page and '"Plays on"' in page and '"Listens with"' in page and "Pipewire.preferredDefaultAudioSink = n" in page and "Pipewire.preferredDefaultAudioSource = n" in page)
ok("ADR 0213: Left and Right walk the chips", "next.parent === chip.parent" in page)
# changed (ADR 0288): the output's level is the wave; the microphone's test keeps its cells.
ok("ADR 0213: the microphone test shows its live level", "PwNodePeakMonitor { id: outPeak" in page and "peak: kind === \"mic\" && root.micTest ? micPeak.peak : -1" in page and "property real peak: -1" in col and "Sound.peakCells(root.peak, 12)" in col)
ok("ADR 0213: the microphone is measured only while testing", "enabled: root.micTest && root.source !== null" in page and "interval: 10000" in page and "Qt.Key_T && vrow.kind === \"mic\"" in page and '"Say something"' in page)
ok("ADR 0213: an app shows its own icon and what it plays", "AppMark {" in col and '"application.icon-name"' in page and '"media.name"' in page)
# changed (ADR 0288): the switch sits by the level.
ok("ADR 0213: a switch by the level mutes all sound", "Toggle {" in page and 'label: "Sound"' in page and "on: !hero.muted" in page and "readonly property bool muted: root.sink !== null && root.sink.audio !== null && root.sink.audio.muted" in page and "root.sink.audio.muted = !root.sink.audio.muted" in page)
ok("ADR 0288: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0288-the-sound-panel-only-what-is-needed.md"))
   and "0288-the-sound-panel-only-what-is-needed.md" in rd("docs/adr/README.md"))
ok("ADR 0213: monitors are not microphones", '.endsWith(".monitor")' in page)
ok("key hints are as tall as their lines", "flow.implicitHeight + 14" in hints and "anchors.bottom: parent.bottom" not in hints)

# ADR 0269: the sound icon is lit by the volume, as the Wi-Fi fan.
sicon = rd("shell/components/SoundIcon.qml")
bar = rd("shell/bar/Bar.qml")
osd = rd("shell/bar/Osd.qml")
ok("ADR 0269: none, one, two or three waves as the volume rises",
   "readonly property int waves: muted || volume <= 0 ? 0 : volume < 0.34 ? 1 : volume < 0.67 ? 2 : 3" in sicon
   and all(f"root.waves >= {n} ? root.color : root.faint" in sicon for n in (1, 2, 3)))
ok("ADR 0269: muted, the same speaker, its outline alone, no waves, a cross in front",
   'fillColor: root.muted ? "transparent" : root.color' in sicon and sicon.count('strokeColor: root.muted ? "transparent"') == 3
   and 'PathSvg { path: "M15 9L21 15M21 9L15 15" }' in sicon and "M4 3L20 21" not in sicon)
ok("ADR 0269: the bar and the OSD draw it from the real volume",
   "SoundIcon { volume: win.sink && win.sink.audio ? win.sink.audio.volume : 0; muted: soundCell.muted" in bar
   and 'visible: win.kind === "sound"' in osd and "volume: win.vol" in osd)
ok("ADR 0269: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0269-the-sound-icon-follows-the-volume.md"))
   and "0269-the-sound-icon-follows-the-volume.md" in rd("docs/adr/README.md"))

n = len(fails)
print(f"shell sound: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
