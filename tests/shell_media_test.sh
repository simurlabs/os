#!/usr/bin/env bash
# The Media panel, quiet and whole (ADR 0209), read from the files; ADR 0226
# (it names the track and its app) also runs shell/services/MediaLogic.js
# with node.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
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

mp = rd("shell/panels/media/MediaPage.qml")
ms = rd("shell/services/Media.qml")
ml = rd("shell/services/MediaLogic.js")
pl = mp + ml  # the page and the words it takes from MediaLogic.js
ok("Media page exists", mp != "")
ok("opens with one large summary line", "id: summary" in mp and "24 * Appearance.textScale" in mp)
ok("the summary says playing, paused or nothing playing", all(w in pl for w in ['"Playing"', '"Paused"', '"Nothing playing"']))
ok("the line under it names the player", "Media.appName" in mp and "function appName" not in mp and "readonly property string appName" in ms)
ok("each key is answered on the summary", "summary.say(" in mp and "interval: 1800" in mp)
ok("the cover is large and square", re.search(r"Layout\.preferredWidth: 164\s*Layout\.preferredHeight: 164", mp) is not None)
ok("no album or player line beside the cover", "trackAlbum" not in mp and "root.p.identity; small" not in mp)
ok("the position eases, never jumps", "Behavior on width" in mp and "reducedMotion" in mp)
ok("Shift+arrows seek ten seconds where the player can", "Qt.ShiftModifier" in mp and "Media.seek(" in mp and "function seek(" in ms and "canSeek" in ms)
ok("no keys at the foot (ADR 0367, Saman); the keys still seek", "hints: root.hints" not in mp and "KeyHints" not in mp and '"Seek"' in pl)
ok("the play button wears the Feel fill, not a ring", "FocusRing" not in mp and "Feel {" in mp)
ok("an empty panel says what to do", "Play music or a video in any app" in mp)
ok("keeps the keyboard when the player changes", "onActiveFocusItemChanged" in mp and "Qt.callLater" in mp and "KeyNavigation" not in mp)
ok("colours are Theme tokens only", not re.search(r'"#[0-9a-fA-F]{3,8}"', mp))
# ADR 0226: Media names the track and its app. The pure part, run with node.
JS = r"""
const fs = require("fs"), vm = require("vm");
const out = {};
let src = "";
try { src = fs.readFileSync(process.argv[1], "utf8"); } catch (e) { console.log("{}"); process.exit(0); }
const c = {};
vm.createContext(c);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), c);
const t = (k, f) => { try { out[k] = f(); } catch (e) { out[k] = "error: " + e.message; } };
t("head", () => c.headline(true, "Blue in Green", "Music"));
t("headApp", () => c.headline(true, "", "Firefox"));
t("headNone", () => c.headline(false, "Blue in Green", "Music"));
t("sub", () => c.subline("Miles Davis", "Music"));
t("subApp", () => c.subline("", "Firefox"));
t("left", () => c.timeLeft(94, 337));
t("leftHour", () => c.timeLeft(0, 3600));
t("leftPast", () => c.timeLeft(400, 337));
t("jump", () => [c.jump(0, 200), c.jump(3, 200), c.jump(9, 200), c.jump(10, 200), c.jump(5, 0)]);
t("vol", () => [c.stepVolume(0.6, 1), c.stepVolume(0.6, -1), c.stepVolume(0.98, 1), c.stepVolume(0.02, -1), c.stepVolume(1, 1)]);
t("pct", () => c.percent(0.6));
t("loop", () => [c.nextLoop("N", "N", "P", "T"), c.nextLoop("P", "N", "P", "T"), c.nextLoop("T", "N", "P", "T")]);
t("chips", () => [c.showChips(0), c.showChips(1), c.showChips(2)]);
t("frac", () => [c.fraction(-5, 100), c.fraction(50, 100), c.fraction(150, 100), c.fraction(10, 0)]);
t("hintsAll", () => c.hints({ player: true, playing: true, prevNext: true, seek: true, volume: true, shuffle: true, loop: true, back: false }).map(h => h[0]));
t("hintsBare", () => c.hints({ player: true, playing: false, prevNext: false, seek: false, volume: false, shuffle: false, loop: false, back: false }).map(h => h[0]));
t("hintsNone", () => c.hints({ player: false, back: true }));
console.log(JSON.stringify(out));
"""
try:
    r = subprocess.run(["node", "-e", JS, os.path.join(root, "shell/services/MediaLogic.js")], capture_output=True, text=True, timeout=30)
    J = json.loads(r.stdout.strip() or "{}")
except (OSError, ValueError, subprocess.TimeoutExpired):
    J = {}
g = J.get
ok("ADR 0226: MediaLogic.js holds the pure part", ml != "" and ".pragma library" in ml)
ok("ADR 0226: the headline is the track's title", g("head") == "Blue in Green" and g("headApp") == "Firefox" and g("headNone") == "Nothing playing")
ok("ADR 0226: the page's large line is the title", "MediaLogic.headline(root.p !== null, Media.title" in mp and "24 * Appearance.textScale" in mp and "maximumLineCount: 2" in mp)
ok("ADR 0226: the line under it says artist · app", g("sub") == "Miles Davis · Music" and g("subApp") == "Firefox" and "MediaLogic.subline(Media.artist, Media.appName)" in mp)
ok("ADR 0226: the time left is said with a minus", g("left") == "\u22124:03" and g("leftHour") == "\u22121:00:00" and g("leftPast") == "\u22120:00")
ok("ADR 0226: the page shows the time left at the right", "MediaLogic.timeLeft(" in mp)
ok("ADR 0226: 0-9 jump to 0%-90% of the track", g("jump") == [0, 60, 180, -1, -1])
ok("ADR 0226: the digit keys go through Media.jump", "Qt.Key_0" in mp and "Qt.Key_9" in mp and "Media.jump(" in mp and "function jump(" in ms)
ok("ADR 0226: a volume step is 5% and stays inside 0..1", g("vol") == [0.65, 0.55, 1, 0, 1] and g("pct") == "60%")
ok("ADR 0226: Up and Down step this player's volume", "Qt.Key_Up" in mp and "Media.stepVolume(" in mp and "MediaLogic.stepVolume(player.volume" in ms)
ok("ADR 0226: repeat cycles None, Playlist, Track", g("loop") == ["P", "T", "N"] and "MprisLoopState.None, MprisLoopState.Playlist, MprisLoopState.Track" in ms)
ok("ADR 0226: players are chips only when there are more than one", g("chips") == [False, False, True] and "visible: MediaLogic.showChips(Media.players.length)" in mp and "Segmented" not in mp)
ok("ADR 0226: each chip shows its app's icon and a dot while it plays", "chip.modelData.desktopEntry" in mp and "visible: chip.modelData.isPlaying" in mp and "Media.chosen = " in mp)
ok("ADR 0226: the cover wears the app's icon, a music line icon without one", "id: badge" in mp and "root.p.desktopEntry" in mp and 'lineIcon: "music"' in mp and "usePicture: false" in mp)
guard = lambda f, cond: re.search(r"function " + f + r"\([^)]*\) \{\s*if \(!root\." + cond + r"\)", ms) is not None
ok("ADR 0226: volume, shuffle and repeat ask *Supported and canControl", all(x in ms for x in ["player.canControl && player.volumeSupported", "player.canControl && player.shuffleSupported", "player.canControl && player.loopSupported"]))
ok("ADR 0226: every call that drives the player is guarded", guard("stepVolume", "canVolume") and guard("setVolume", "canVolume") and guard("toggleShuffle", "canShuffle") and guard("cycleLoop", "canLoop") and guard("seekTo", "canSeek"))
ok("ADR 0226: volume, shuffle and repeat show only where the player has them", "visible: Media.canVolume" in mp and "visible: Media.canShuffle" in mp and "visible: Media.canLoop" in mp)
ok("ADR 0226: a drag on the line seeks on release", "onPositionChanged" in mp and "Media.seekTo(line.dragAt * root.p.length)" in mp and "MediaLogic.fraction(" in mp and g("frac") == [0, 0.5, 1, 0])
ok("ADR 0226: the keys at the foot name only what the player can do", g("hintsAll") == ["Space", "←→", "Shift+←→", "0–9", "↑↓", "S", "R", "Esc"] and g("hintsBare") == ["Space", "Esc"] and g("hintsNone") == [["Esc", "Back"]])
ok("ADR 0226: shuffle and repeat have line icons", all('"' + n + '":' in rd("shell/components/Icons.js") for n in ["shuffle", "repeat", "repeat-1"]))
ok("ADR 0226: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0226-media-names-the-track-and-its-app.md")) and "0226-media-names-the-track-and-its-app.md" in rd("docs/adr/README.md"))
print(f"shell media: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
