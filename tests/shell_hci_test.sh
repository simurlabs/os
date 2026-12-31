#!/usr/bin/env bash
# How panels answer a person (ADR 0200), read from the files:
#  - one Feel behind rows: chosen fill, pointer fill, busy line, armed fill;
#    never an edge at a row's start;
#  - the keys at a panel's foot are the ones the chosen row takes;
#  - what just happened is said on the row for a moment;
#  - a destructive key asks for a second press;
#  - an empty list says what to do;
#  - the panel opens with its answer (a large summary line);
#  - bars move to a new value, never jump;
#  - the keyboard never falls off a panel when rows are made again.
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

feel = rd("shell/components/Feel.qml")
bt = rd("shell/panels/bluetooth/BluetoothPage.qml")
snd = rd("shell/panels/sound/SoundPage.qml")
vol = rd("shell/components/VolumeRow.qml")

ok("Feel exists", feel != "")
ok("Feel has chosen, pointer, busy and armed states", all(w in feel for w in ["property bool selected", "HoverHandler", "property bool busy", "property bool armed"]))
ok("Feel's busy line runs along the foot", "anchors.bottom: parent.bottom" in feel and "loops: Animation.Infinite" in feel)
ok("Feel draws no edge at a row's start", not re.search(r"anchors\.left:\s*parent\.left[^}]*width:\s*[1-4]\b", feel, re.S))
ok("Feel eases with the shell's glass motion, none when reduced (ADR 0298)", "Theme.glassIn" in feel and "Theme.glassOut" in feel and "Theme.reducedMotion" in feel)
ok("Bluetooth rows use Feel", "Feel {" in bt and "busy: row.busy" in bt and "armed: row.armed" in bt)
ok("Sound rows use Feel", "Feel {" in vol)
# changed (ADR 0290): no key hints row; the keys still work.
ok("Bluetooth keys still work with no hints row", "KeyHints" not in bt and "d.disconnect()" in bt and "d.pair()" in bt)
ok("Bluetooth says what just happened", "function flashFor" in bt and '"✓ " + root.flashText' in bt and "Instantiator" in bt)
ok("Forget asks for a second Delete", "k.armed = true" in bt and "Delete again to forget" in bt)
# changed (ADR 0349): Nearby searches on its own; it says only Searching….
ok("Nearby says only that it is searching", "Press S to look for devices." not in bt and '"Searching…"' in bt)
btjs = rd("shell/services/Bt.js")  # ADR 0212: the words live in Bt.js
ok("Bluetooth opens with its answer", "Bt.headline(root.on, root.connected.length)" in bt and '" connected"' in btjs and "Nothing connected" in btjs and "26 * Appearance.textScale" in bt)
# changed (ADR 0290): the battery is a ring, redrawn when it changes.
ok("Battery ring redraws when it changes", "onShareChanged: requestPaint()" in bt)
# changed (ADR 0246): the level follows the hand in the same frame; nothing eases behind the pointer
ok("Volume bars and knob follow the hand, never lag", "Behavior on width" not in vol and "Behavior on x" not in vol and "radius: width / 2" in vol)
ok("Sound keeps the keyboard when rows are made again", "onActiveFocusItemChanged" in snd and "f === null || f === root" in snd)
ok("Bluetooth keeps the keyboard when rows are made again", "onActiveFocusItemChanged" in bt and "f === null || f === root" in bt)

# ADR 0202: panels are framed as windows are; no ring inside the frame.
card = rd("shell/components/Card.qml")
theme = rd("shell/services/Theme.qml")
seg = rd("shell/components/Segmented.qml")
ok("the theme carries the windows' frame width", "windowBorder" in theme and "window_border" in theme)
ok("a framed card wears the accent at the windows' width", "root.frame ? Theme.accent" in card and "root.frame ? Theme.windowBorder" in card)
# changed (ADR 0245): the menu is the shell's own surface, square and with no line around it
# changed (ADR 0246, 0247): the panels and the tray's menu are the shell's surface too
ok("the tray's menu wears no frame: the shell's surface", "Surface {" in rd("shell/bar/TrayMenu.qml") and "frame: true" not in rd("shell/bar/TrayMenu.qml"))
ok("the panels wear no frame: the shell's surface", "Surface {" in rd("shell/panels/Panel.qml") and "frame: true" not in rd("shell/panels/Panel.qml"))
ok("the menu wears no frame: the shell's surface", "Surface {" in rd("shell/launcher/Launcher.qml") and "frame: true" not in rd("shell/launcher/Launcher.qml"))
# changed (ADR 0248): the shell's surface is edged by the theme's hairline, not the windows' accent frame
surf = rd("shell/components/Surface.qml")
ok("the shell's surface wears the theme's hairline by default", "Appearance.edgeLikeWindows ? Theme.accent : Theme.border" in surf and "Appearance.edgeLikeWindows ? Theme.windowBorder : Theme.borderWidth" in surf)
# ADR 0249: Appearance's edge knob draws it like the windows' border.
apq = rd("shell/services/Appearance.qml")
apv = rd("shell/launcher/appearance/AppearanceView.qml")
ok("the edge is like the windows' only when chosen, a hairline otherwise", 'readonly property bool edgeLikeWindows: choice.edge === "window"' in apq and 'edge: "hairline"' in apq and 'edge: "--edge"' in apq)
ok("Appearance offers the menu and panel edge: hairline or like windows", '"Menu and panel edge"' in apv and '{ id: "hairline", label: "Hairline" }' in apv and '{ id: "window", label: "Like windows" }' in apv and "Appearance.set({ edge: id })" in apv)
sl = rd("shell/components/ScrollList.qml")
la = rd("shell/launcher/Launcher.qml")
ok("the page's live picture stays in view while the page scrolls", "y: Math.max(shotSlot.y, root.viewTop)" in apv and "viewTop: pageScroll.contentY" in la)
blk = apv[apv.find("visible: shot.y > shotSlot.y"):apv.find("id: shot\n")]
ok("the pinned picture takes the clicks meant for the rows beneath it, not the wheel", "id: pinnedBlocker" in blk and "acceptedButtons: Qt.AllButtons" in blk and "hoverEnabled: true" in blk and "onWheel" not in blk)
ok("a focused row is revealed below the pinned picture, never behind it", "property real topInset: 0" in sl and "p.y < root.contentY + root.topInset" in sl and "appearance.item.pinnedHeight" in la)
ok("the page's live picture shows a panel edged as chosen, at the window border's width when like windows", "id: panelShot" in apv and 'readonly property bool likeWindows: root.edge === "window"' in apv and "border.color: likeWindows ? root.ink : root.t.border" in apv and "border.width: likeWindows ? root.border : 1" in apv)
# Later siblings draw on top in QML: the hairline must come after the content.
ok("the hairline draws over the surface's content, so a strip at its edge never hides it", "id: inner" in surf and "border.color: Appearance" in surf and surf.index("id: inner") < surf.index("border.color: Appearance") and surf.rstrip().endswith("}") and "z:" not in surf)
ok("a choice is chosen by a fill, not a ring in the frame", "FocusRing" not in seg and "Theme.glassHover" in seg)

# ADR 0203: Display follows ADR 0200.
dsp = rd("shell/panels/display/DisplayPage.qml")
# changed (ADR 0214): the large line is the screen's name, 22 px like Sound
# changed (ADR 0287): no large line; what is said shows only while there is something to say.
ok("Display says only what there is to say", "id: summary" in dsp and "22 * Appearance.textScale" not in dsp)
ok("Display says what happened on the summary, and what a change being set does (ADR 0337)", "function say(t)" in dsp and "root.applying && root.pending" in dsp)
# changed (ADR 0214): Enter tries a change (A still does)
# changed (ADR 0287): no key hints row; the keys still work.
ok("Display keys still work with no hints row", "KeyHints" not in dsp and "root.makeMain();" in dsp and "apply();" in dsp)
ok("Display keeps the keyboard", "onActiveFocusItemChanged" in dsp and "KeyNavigation" not in dsp)
# changed (ADR 0214): the rows show every choice as a chip instead of arrows
ok("Display rows show their choices, Left and Right move them", "component ChoiceRow" in dsp and "Qt.Key_Left || k === Qt.Key_H" in dsp)

# ADR 0204: Wi-Fi follows ADR 0200.
wp = rd("shell/panels/wifi/WifiPage.qml")
wr = rd("shell/panels/wifi/WifiRow.qml")
# changed (ADR 0289): the network, large, with its switch.
ok("Wi-Fi opens with the network, large", "id: summary" in wp and "26 * Appearance.textScale" in wp)
ok("Wi-Fi says it joined on the summary", 'summary.say("Connected")' in wp and "signal asked(string ssid)" in wr)
ok("Wi-Fi rows answer with Feel: chosen, busy, armed", re.search(r"Feel \{\s*selected: row\.selected\s*busy: row\.busy\s*armed: row\.armed", wr) is not None)
# changed (ADR 0304): the page keeps the armed network by name, so a row
# made again by the live signal is still armed; the row asks it.
ok("Wi-Fi forgets only on a second Delete", re.search(r"if \(row\.armed\) \{\s*row\.disarm\(\);\s*Status\.forget\(net\.ssid\);\s*\} else \{\s*row\.arm\(\);", wr) is not None and re.search(r"onArm: \{\s*root\.armed = modelData\.ssid;\s*armedFor\.restart\(\);", wp) is not None and "Delete again to forget" in wr)
# changed (ADR 0289): no key hints row; the keys still work.
ok("Wi-Fi keys still work with no hints row", "KeyHints" not in wp and "Status.forget" in rd("shell/panels/wifi/WifiRow.qml"))
ok("Wi-Fi keeps the keyboard when the list is made again", "function refind()" in wp and "root.chosen" in wp and "KeyNavigation" not in wp + wr)
ok("Wi-Fi says what to do when nothing is in range", "No networks" in wp)
ok("Wi-Fi has no accent box round the network in use", "border.color: root.activeNet ? Theme.accent" not in wp and "color: Theme.accentSoft" not in wp)

# ADR 0205: Keyboard follows ADR 0200.
# changed (ADR 0227): the bar's panel is the answer (26 px); the layout rows
# and their keys live in the menu's Keyboard.
kbar = rd("shell/panels/keyboard/KeyboardPage.qml")
kp = rd("shell/launcher/keyboard/KeyboardView.qml")
ok("Keyboard opens with one large summary line", "id: summary" in kbar and "26 * Appearance.textScale" in kbar)
ok("Keyboard layouts answer with Feel and are chosen by a fill", "Feel { selected: row.selected; armed: row.armed }" in kp.replace("\n", " ") or "armed: row.armed" in kp)
ok("Keyboard removes only on a second Delete", "Delete again to remove" in kp)
ok("Keyboard keys still work with no hints row (Saman, ADR 0340)", "KeyHints" not in kp and "Qt.Key_Delete" in kp)
ok("Keyboard keeps the keyboard when the list is made again", "function refind()" in kp and "KeyNavigation" not in kp)
ok("Keyboard has no ring round rows", "FocusRing" not in kp + kbar)

# ADR 0208: quieter panels.
ph = rd("shell/components/PageHeader.qml")
ui = rd("shell/services/Ui.qml")
pn = rd("shell/panels/Panel.qml")
sh = rd("shell/shell.qml")
ok("Headers carry only the back arrow, the title and an optional control", "KeyChord" not in ph and "accentSoft" not in ph and "property string icon" not in ph)
# changed (ADR 0367): no panel has keys at its foot any more (Saman); the
# keys' light still waits for the keyboard.
ok("No keys at a panel's foot; the keys' light waits for the keyboard", "KeyHints.qml" not in __import__("os").listdir(__import__("os").path.join(root, "shell", "components")) and "property bool keysShown: false" in ui)
ok("A click opens a panel without the keys; bar mode with them", "root.keysShown = root.barMode;" in ui)
# (ADR 0246: the page sits one level deeper, so the indentation is not part of the check)
ok("A panel's key or any key pressed in it shows the keys", "Ui.toggle(page); Ui.keysShown = true;" in sh and re.search(r"Ui\.keysShown = true;\n\s*if \(k === Qt\.Key_Escape\)", pn) is not None)
ok("Wi-Fi numbers show only once the keyboard is in use", "visible: Ui.keysShown" in wr)
np = rd("shell/panels/notifications/NotificationsPage.qml")
# ADR 0225 gives each app's header its icon (22 px) and count, as Saman chose.
ok("Notifications name the app in quiet words, with its icon and count, no x", "size: 22" in np and "text: group.modelData.rows.length" in np and "Close every" not in np)
# ADR 0209: Media takes the same rules.
mdp = rd("shell/panels/media/MediaPage.qml")
ok("Media opens with one large summary line", "id: summary" in mdp and "24 * Appearance.textScale" in mdp)
ok("Media says what each key did", "summary.say(" in mdp and "interval: 1800" in mdp)
# changed (ADR 0367): no key-hint footer (Saman); the keys still work.
ok("Media keys still work with no hints row", "KeyHints" not in mdp and "hints:" not in mdp and "Media.seek(" in mdp)
ok("Media keeps the keyboard when the player changes", "onActiveFocusItemChanged" in mdp and "KeyNavigation" not in mdp)
# ADR 0210: Updates takes the same rules.
upp = rd("shell/panels/updates/UpdatesPage.qml")
ok("Updates opens with one large summary line", "id: summary" in upp and "24 * Appearance.textScale" in upp)
ok("Updates shows its work with Feel's busy line on the row", "busy: Updates.updating" in upp and "busy: Updates.checking" in upp)
ok("Updates rolls back only on a second Enter", "Enter again to roll back" in upp)
ok("Updates keys still work with no hints row (ADR 0367)", "KeyHints" not in upp and "hints:" not in upp and "Enter again to roll back" in upp)
# ADR 0389: no description drawn, the context still spoken.
pr = rd("shell/components/PanelRow.qml")
ok("a row's spoken words reach the screen reader and are never drawn", 'property string spoken: ""' in pr and "[spoken, detail, value]" in pr and "text: root.spoken" not in pr and "text: spoken" not in pr)
kv = rd("shell/launcher/keyboard/KeyboardView.qml")
pv = rd("shell/launcher/pointer/PointerView.qml")
ok("Repeat and Wait say what they are for, aloud only", 'spoken: "when a key is held"' in kv and 'spoken: "before it repeats"' in kv and 'detail: "before it repeats"' not in kv)
ok("natural scrolling says what it does, aloud only", 'spoken: "content follows your fingers"' in pv and 'spoken: "content follows the wheel"' in pv and "detail: \"content follows" not in pv)

print(f"shell hci: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
