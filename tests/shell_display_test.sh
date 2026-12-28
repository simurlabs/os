#!/usr/bin/env bash
# The Display panel (ADR 0203, 0214, 0254), read from the files:
#  - the answer first: the chosen screen's name, large, and its size, rate,
#    scale and rotation under it, or what a change waiting will do;
#  - the screens drawn as they are laid out, to their true proportion, with
#    the wallpaper, their numbers and names, even with one screen; dragged
#    or moved with Shift and an arrow, a screen snaps beside another and
#    glides there on the render thread;
#  - brightness, night light, then the chosen screen's own settings: on or
#    off (never the last), main screen, a copy of another, resolution,
#    refresh rate, text size, rotation, variable refresh where it is taken;
#  - every change is set at once and kept (ADR 0337; `simurvan
#    monitors try --layout`): Enter keeps, Esc puts back, Backspace undoes
#    before it is tried; the time left empties on the render thread.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, sys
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

page = rd("shell/panels/display/DisplayPage.qml")
mp = rd("crates/simurvan-cli/src/monitor_panel.rs")
cli = rd("crates/simurvan-cli/src/main.rs")

# ADR 0317: an external screen's own brightness, in its own section.
sec = page.split("id: onRow")[1] if "id: onRow" in page else ""
ok("ADR 0317: the screen's own Brightness row sits after Use this screen, before Shows", "id: lightRow" in sec and sec.index("id: lightRow") < sec.index("id: mirrorRow"))
lrow = page.split("id: lightRow")[1].split("\n            }")[0] if "id: lightRow" in page else ""
ok("ADR 0317: it shows only once the screen said its level, and moves through the pacing", "visible: root.light >= 0" in lrow and "onMoved: v => root.moveLight(v)" in lrow and 'title: "Brightness"' in lrow)
ok("ADR 0317: read after the screens are listed, once a screen, never during the open", "onLoadingChanged: if (!loading)" in page and "Qt.callLater(root.readLight)" in page and "root.loading || lightReader.running" in page and "root.lightAsked[root.cur.name]" in page)
svc = rd("shell/services/ScreenLights.qml")
ok("ADR 0317: every write goes through the ScreenLights service and ScreenLight.plan; the reply only through readResult", "ScreenLights.move(name, v)" in page and "ScreenLight.plan(root.plan, ev)" in svc and "ScreenLight.readResult(code, text, asked)" in page and page.count('"monitors", "brightness"') == 1 and svc.count('"monitors", "brightness"') == 1)
ok("ADR 0317 (Greptile on #374): the writes outlive the page; a refused screen is read again once its writes settle", "pragma Singleton" in svc and "signal settled(string name)" in svc and "function onSettled(name)" in page and "function onRefused(name)" in page and "if (!ScreenLights.takesRead(root.cur.name))" in page)
ok("ADR 0317: a refused write reads the screen again", "root.refused(name)" in svc and "root.forget(name)" in page.split("function onRefused(name)")[1][:200])
ok("the old embedded page is gone", not os.path.exists(os.path.join(root, "shell/panels/pages/MonitorPage.qml")))
# changed (ADR 0214): the screen's name is the large line; size, rate,
# text size and space under it, or what a change waiting will change
# changed (ADR 0287): only what a person needs: no large line and no
# numbers from the bar; they stay for a screen reader.
ok("ADR 0287: no title, no line of numbers; the numbers stay for a screen reader", "22 * Appearance.textScale" not in page and "visible: showBack" in page and "Accessible.description: root.cur ? Display.screenTitle(root.cur)" in page)
# Review of #341: the numbers live on the page, always there, not on a line that hides.
ok("ADR 0287 (#341 review): the screen's numbers are on the page for a screen reader, not on a line that hides", "Accessible.role: Accessible.Pane" in page and "Accessible.name: sumText.text" in page and page.index("Accessible.description: root.cur") < page.index("id: summary"))
ok("ADR 0287 (#341 review): the first list of screens takes the keyboard to the map, once", "Qt.callLater(root.placeOnMap)" in page and "if (root.placedOnMap)" in page and "map.forceActiveFocus()" in page.split("function placeOnMap()")[1].split("\n    }")[0])
ok("ADR 0287, 0337: what is said shows only while there is something to say (a change being set, a screen off)", 'visible: root.cur !== null && (summary.said !== "" || root.applying' in page)
ok("ADR 0287: no hint under the map, no count of screens, no key hints", '"Drag a screen to move it"' not in page and '" screens on · main: "' not in page and "KeyHints" not in page and "hints:" not in page)
ok("ADR 0337: the map with every screen, even one (its tile opens its card); Identify an eye on it", "visible: root.screens.length > 0" in page and "drag.target: root.many && !root.applying ? tile : null" in page and 'name: "eye"' in page and "onClicked: root.identify()" in page)
ok("ADR 0337: no trial: no keep or put back, no countdown, no Try strip; every choice is set at once and kept", "id: strip" not in page and "secondsLeft" not in page and "id: countdown" not in page and "function keep()" not in page and "function revert()" not in page and "property bool trying" not in page and "Keep this?" not in page and "Qt.callLater(root.apply);" in page and '"simurvan", "monitors", "set", "--layout"' in page and '"monitors", "keep"' not in page and '"monitors", "try"' not in page)
ok("ADR 0337 (review on #396): no change is taken until the screens are read back; a change that fails is said and the screens shown as they are", "root.applying = false;\n                root.screens = got;" in page and "root.reload();" in page.split("id: setter")[1].split("Timer")[0] and "setErr.text" in page and "settleRead" not in page)
ok("ADR 0337 (review on #396): a change's error outlives the read after it; the next change clears it", "readonly property string error: setError !== \"\" ? setError : readError" in page and "root.readError = \"\";" in page and "root.setError = \"\";\n        setter.command" in page and "root.error = " not in page)
ok("ADR 0337 (review on #396): an off screen or a copy opens its card from its chip, by either button", "acceptedButtons: Qt.LeftButton | Qt.RightButton" in page and "onClicked: root.openCard(chip.index)" in page)
ok("ADR 0337 (review on #396): the card opens on its first shown row, whichever it is", "[resRow, hzRow, scaleRow, turnRow, onRow, lightRow, mirrorRow].find(r => r.visible) || cardClose" in page)
ok("ADR 0337 (review on #396): chips shrink to share a short line, never grow past their word", "Layout.fillWidth: true\n                    Layout.preferredWidth: natural\n                    Layout.maximumWidth: natural" in page)
ok("size, rate, text size and space under it", "Display.summary(root.cur.width, root.cur.height, root.cur.refresh, root.cur.scale" in page)
ok("ADR 0214, 0254: a change being set says what changes", "Display.pendingLine(" in page and "root.applying && root.pending !== \"\" ? root.pending" in page and '". Enter tries it."' not in page)
ok("brightness keeps a floor", "Math.max(5, v)" in page)
ok("night light is a row that says what it did", 'title: "Night light"' in page and 'say(on ? "On" : "Off")' in page)
for row in ["scaleRow", "turnRow"]:
    ok(row + " steps", "id: " + row in page)
# ADR 0275: no resolution or rate to pick; the screen runs at its native
# resolution and fastest rate there, said in the line under its name.
for row in ["sizeRow", "rateRow"]:
    ok("ADR 0275: no " + row, "id: " + row not in page)
ok("ADR 0337 (after 0275): Resolution and Refresh rate are back, in the screen's card only; a size goes to its fastest rate with a sharp text size", page.count('title: "Resolution"') == 1 and page.count('title: "Refresh rate"') == 1 and "Display.modeFor(root.cur ? root.cur.modes : [], k, 0, root.d ? root.d.step : 120)" in page and "options: root.sizes.map(z => [z.key, z.label])" in page and "Display.rateLabel(hz)" in page and page.index("id: resRow") < page.index("id: hzRow") < page.index("id: scaleRow") < page.index("id: turnRow") < page.index("id: onRow"))
ok("ADR 0275: the panel says the rate is set for you", "ADR 0275" in page)
# changed (ADR 0214): rotation names are short chips, scale is Text size
disp = rd("shell/services/Display.js")
ok("rotation has four plain names, short enough for one line (ADR 0337)", '"Normal", "Right", "Flipped", "Left"' in disp and "Display.turnShort(t)" in page)
crow = page.split("component ChoiceRow")[1] if "component ChoiceRow" in page else ""
ok("ADR 0337: every choice sits on one line; chips share it when the words do not fit, a long word cut short", "RowLayout {\n            id: chips" in crow and "Flow {" not in crow and "Layout.preferredWidth: natural" in crow and "readonly property real natural: cl.implicitWidth + 24" in crow and "Layout.minimumWidth: 28" in crow and "elide: Text.ElideRight" in crow)
ok("ADR 0337: Scale steps through whole and quarter steps (to 4) and the one in use, one line, - and +", 'title: "Scale"' in page and "StepRow {" in page and "component StepRow" in page and "Display.niceScales(root.scales, [root.cur ? root.cur.scale : 0, root.d ? root.d.step : 0])" in page and 'name: "minus"' in page and 'name: "plus"' in page and "Qt.Key_Minus" in page and 'title: "Text size"' not in page)
ok("ADR 0214: every choice shows as a chip", "component ChoiceRow" in page and page.count("ChoiceRow {") == 4)
# changed (ADR 0287): the chip in use is the accent pill; one chosen to try wears the accent's edge.
ok("ADR 0287: the chip in use is the pill, the chosen one the accent's edge", "readonly property bool pill: isChosen && isInUse" in page and "gradient: pill ? pillFill : null" in page and "isChosen ? Theme.accent" in page and "Theme.accentSoft" in page)
ok("ADR 0214, 0337: Left and Right move the choice, set at once", "cr.picked(cr.options[i][0])" in page)
ok("ADR 0214: night light is a switch", 'label: "Night light"' in page and "on: Status.nightLight" in page)
ok("ADR 0287: a tile shows its name; no size or rate on it", "Display.sizeText(tile.dd.w, tile.dd.h)" not in page and "Display.screenWord(tile.ss)" in page)
ok("ADR 0337 (after 0287): no variable refresh choice in the panel; a try keeps the screen's own", "Variable refresh" not in page)
ok("ADR 0287: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0287-the-display-panel-only-what-is-needed.md"))
   and "0287-the-display-panel-only-what-is-needed.md" in rd("docs/adr/README.md"))
ok("a change shows in the accent", page.count("? Theme.accent :") >= 5)
ok("ADR 0337: no A, Backspace, keep or revert keys", "Qt.Key_A" not in page and "keep()" not in page and "revert()" not in page and "Qt.Key_Backspace" not in page)
ok("the try carries the rotation", "transform: d.turn" in disp)
ok("the CLI takes --transform", "transform: Option<u8>" in cli and "transform," in cli)
ok("a rule keeps a turned screen turned", "pub fn turned(" in mp and "screen.transform" in mp and "pub transform: u8" in mp)
ok("no screens is said plainly", "No screen answered." in page)

# ADR 0254: the layout is the panel's picture.
ok("0254: the drawing shows even one screen", "visible: root.screens.length > 0" in page and "id: map" in page)
ok("0254: a tile per screen, kept while the drafts change", "model: root.screens.length" in page and "component ScreenTile" in page)
ok("0254: true proportion: logical size times one factor", "sz.w * map.k" in page and "sz.h * map.k" in page and "Display.logical(dd)" in page)
ok("0254: the desktop's wallpaper, decoded small, else the theme's face", "Appearance.wallpaper !== \"\" ? Appearance.wallpaper : Theme.wallpaper" in page and "sourceSize.width: 320" in page and "asynchronous: true" in page and "GradientStop" in page)
ok("0254: number and name on each screen; ADR 0337: the main screen's mark on each", "root.numbers[tile.dd ? tile.dd.name" in page and "id: mainMark" in page)
ok("0254: a screen glides to its place on the render thread, never by layout", "XAnimator {" in page and "YAnimator {" in page and "Behavior on x" not in page and "Behavior on y" not in page and "NumberAnimation" not in page)
ok("0254: a drop snaps beside another screen, shown while dragging", "Display.snap(root.drafts, tile.index" in page and "map.ghost" in page and "root.drop(tile.index, lx, ly)" in page)
ok("0254: Shift and an arrow move the chosen screen", "event.modifiers & Qt.ShiftModifier" in page and "root.move(dir)" in page and "Display.nudge(root.drafts" in page)
ok("0254: the drawing is never mirrored", "LayoutMirroring.enabled: false" in page)
ok("0254: off and copies in a tray under the drawing", "id: tray" in page and "Display.stateLine(" in page)
ok("0254: never the last screen off", '"One screen always stays on"' in page and "root.shownCount <= 1" in page)
ok("0254: the lid owns a built-in screen it turned off", "function lidOff(" in page and '"Off while the lid is closed"' in disp)
ok("0254: the copy row; ADR 0337: no Main screen row (the mark on the map) and no variable refresh row (a detail; the screen keeps its own)", "id: mainRow\n" not in page and "id: mirrorRow" in page and "id: vrrRow" not in page and "setVrr" not in page)
ok("0254: identify shows each screen's number on it, only while asked", "model: root.identifying ? Quickshell.screens : []" in page and '"simurvan-identify"' in page and "mask: Region {}" in page)
ok("0254, 0337: one set for the whole layout", '"monitors", "set", "--layout", Display.layoutJson(root.screens, root.drafts, root.main)' in page)
ok("ADR 0337: no time left to empty", "id: drain" not in page and "duration: 15000" not in page)
ok("ADR 0337: a change being set blocks the next until it is done", "if (root.applying || root.at < 0)" in page and "if (!root.changed || root.applying)" in page)
ok("0254: a screen plugged in while open is read again", "onRawEvent" in page and '"monitoradded"' in page)
ok("0337: the CLI sets a whole layout with no trial, and puts it back when it cannot save it", "pub fn set_layout(json: &str)" in mp and "fn commit(" in mp and "Set {" in cli)
ok("0254: the CLI takes a whole layout and checks it", "pub fn plan_layout(" in mp and '"at least one screen stays on"' in mp and "touches no other screen" in mp and "layout: Option<String>" in cli)

# ADR 0337: the screen is its own menu.
def block_at(text, at):
    # The block whose opening brace is the first after `at`, by brace count.
    i = text.find("{", at)
    if i < 0:
        return ""
    depth = 0
    for n in range(i, len(text)):
        if text[n] == "{":
            depth += 1
        elif text[n] == "}":
            depth -= 1
            if depth == 0:
                return text[i:n + 1]
    return ""
_card_at = page.rfind("FocusScope", 0, page.find("id: card\n")) if "id: card\n" in page else -1
cardSec = block_at(page, _card_at) if _card_at >= 0 else ""
ok("ADR 0337 (review on #396): the card's end marker follows the card's own closing brace", cardSec != "" and page[page.index(cardSec) + len(cardSec):].lstrip().startswith("// End of the screen's card (ADR 0337)."))
ok("ADR 0337: every per-screen setting lives in the card, none in the panel", all(("id: " + r) in cardSec for r in ["resRow", "hzRow", "onRow", "lightRow", "mirrorRow", "scaleRow", "turnRow"]) and page.count("id: scaleRow") == 1 and "SectionTitle" not in page)
ok("ADR 0337: closed, the panel is the screens, brightness and night light", "visible: root.cardOpen && root.cur !== null" in page and "property bool cardOpen: false" in page and page.index("id: card\n") < page.index("id: bright") and page.index("id: map") < page.index("id: card\n"))
ok("ADR 0337: a right click on a tile, a click on the chosen one, or Menu / Shift+F10 opens it; Esc or its x closes it", "acceptedButtons: Qt.RightButton\n            onTapped: root.openCard(tile.index)" in page and "else if (wasChosen)" in page and "k === Qt.Key_Menu || (k === Qt.Key_F10 && shift)" in page and "k === Qt.Key_Escape && root.cardOpen" in page and "onClicked: root.closeCard()" in page)
ok("ADR 0337: its notch points at its tile, its line says what it will be", "readonly property real aim:" in page and "map.ox + (root.d.x + z.w / 2) * map.k" in page and "Display.cardLine(root.cur, root.d)" in page)
ok("ADR 0337: Enter on the map opens the chosen screen's card", "// Every change is already set (ADR 0337): Enter opens the screen.\n                        root.openCard(root.at);" in page)
ok("ADR 0337: it takes the keyboard when it opens, on its first row", "Qt.callLater(() => card.forceActiveFocus())" in page and "first.forceActiveFocus()" in page)
wall = rd("shell/bar/Wallpaper.qml")
ui = rd("shell/services/Ui.qml")
ok("ADR 0337: a right click on a screen's empty desktop opens that screen's card; other clicks stay the compositor's", "acceptedButtons: Qt.RightButton" in wall and "onTapped: Ui.openScreen(win.modelData.name)" in wall and "function openScreen(name)" in ui and 'property string askScreen: ""' in ui and "function answerAsk()" in page and "root.answerAsk();" in page)

mk = page.split("id: mainMark")[1].split("// Name, size and rate")[0] if "id: mainMark" in page else ""
ok("ADR 0337: every screen on the map carries the main mark at its top right; filled on the main one; a click on another makes it main and tries it", "anchors.right: parent.right" in mk and "z: 5" in mk and "color: isMain ? Theme.accent" in mk and 'name: "home"' in mk and "onClicked: root.makeMain(tile.index)" in mk and "enabled: !mainMark.isMain && !root.applying" in mk and "Accessible.role: Accessible.Button" in mk)
mm = page.split("function makeMain(i)")[1].split("\n    }")[0] if "function makeMain(i)" in page else ""
ok("ADR 0337: making a screen main (the mark, or M on the map) picks it, sets it and tries it at once; never a screen that shows nothing", "root.main = x.name;" in mm and "apply();" in mm and "!Display.shows(x)" in mm and "root.main === x.name" in mm and "root.makeMain();" in page)

print(f"shell display: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
