#!/usr/bin/env bash
# System, the menu's settings tab (ADR 0340), as the files have it: the tab
# is named System and its two columns are a page of the card; every
# setting opens a page of the menu or one of its actions that exists; Bar,
# Security, Updates and Fix a problem are pages of System that go back to
# it; its search finds the settings and the actions inside its pages. The
# keys are driven in tests/system_keys_test.sh.
#
#   tests/system_keys_test.sh   (keys, qmltestrunner)
#   tests/shell_system_tab_test.sh  (this, files)
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY'
import json, re, sys, os
root = sys.argv[1]
def read(p): return open(os.path.join(root, p), encoding="utf-8").read()
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1; print("ok   " + name)
    else:
        failed += 1; print("FAIL " + name)

mt = read("shell/services/MenuText.js")
L = read("shell/launcher/Launcher.qml")
sv = read("shell/launcher/system/SystemView.qml")
bv = read("shell/launcher/bar/BarView.qml")
lv = read("shell/launcher/system/SysListView.qml")
sl = read("shell/launcher/system/SystemLists.js")
sr = read("shell/launcher/system/SystemRow.qml")
ui0 = read("shell/services/Ui.qml")
menu = read("shell/services/Menu.qml")
actions = {a["id"] for a in json.loads(read("system/usr/share/simurvan/actions.json"))["actions"]}

ok("0340: the tab is named System", '{ id: "settings", title: "System"' in mt)
ok("0340: the System tab is its page of the card", 'if (id === "settings" && Ui.menuPage === "")' in L and 'if (win.tab === "settings" && Ui.menuPage === "")' in L)
ok("0340: back from System is home, as from Install", 'win.tab === "install" || win.tab === "settings"' in L)
ok("0340: the card loads System, Bar and the short lists on this screen only",
   all(f'active: {c} && win.onThisScreen' in L for c in ['Ui.menuPage === "settings"', 'Ui.menuPage === "bar"', 'Ui.menuPage.startsWith("syslist:")']))
ok("0340 review: Bar and the lists go back through closePage: System from System, home from elsewhere", L.count('onBack: Ui.menuPage = "settings"') == 0 and L.count("onBack: win.closePage()") >= 5)
ok("0340: the keys of a page reach it", 'Ui.menuPage === "settings" ? systemView.item' in L and 'Ui.menuPage === "bar" ? barView.item' in L and 'startsWith("syslist:") ? sysListView.item' in L)
ok("0340: System searches its own settings and the actions inside its pages, each with its page", "Lists.find(root.words, root.sections, Menu.items)" in sv and "path: s.title" in sl and "path: lists[k].title" in sl and "searchSettings" not in L)
ok("0340: Menu opens an action by its id", "function openId(id)" in menu and "items.find(it => it.id === id)" in menu)

tiles = re.findall(r'id: "([a-z]+:[a-z:-]+)"', sv)
pages = [t for t in tiles if t.startswith("page:")]
acts = [t for t in tiles if not t.startswith("page:")]
ok("0340: twenty-two tiles in six sections, Fonts (ADR 0339), Touchpad (ADR 0344), Layouts (ADR 0370), Glass and Rounded corners (ADR 0371) with them (" + str(len(tiles)) + ")", len(tiles) == 22 and sv.count("title: \"") >= 25)
dv = read("shell/launcher/defaults/DefaultsView.qml")
ok("0344: Default apps is its own section, after Input, its icon a window of apps", re.search(r'title: "Input",.*?title: "Default apps",\s*icon: "app-window"', sv, re.S) is not None and "Input and apps" not in sv)
ok("0344: its rows are the kinds Defaults reads, each with the app that opens it now or no word", "Defaults.rows" in sv and '"page:defaults:" + r.kind' in sv and 'r.default ? r.default.name : ""' in sv and "Defaults.load()" in sv)
ok("0344: the list not read, the whole page is still a row", 'id: "menu:defaults"' in sv)
ok("0344: Enter on a kind opens Default apps with its drawer open; back is System on the same row", "Ui.defaultsKind" in sv and "Ui.defaultsKind" in dv and "Ui.systemSec" in sv and "Ui.systemPick" in sv and 'property string defaultsKind: ""' in ui0 and "property int systemSec: -1" in ui0)
ok("0344: the kinds are found by their names and by default, browser, terminal", "default app" in sv)
ok("0340: every tile that is not a page is an action of the menu (" + ", ".join(a for a in acts if a not in actions) + ")", all(a in actions for a in acts))
ok("0340: the pages are Bar, Fonts (ADR 0339), Layouts (ADR 0370), Touchpad (ADR 0344) and the three short lists", sorted(pages) == ["page:bar", "page:fonts", "page:layouts", "page:pointer", "page:syslist:fix", "page:syslist:security", "page:syslist:updates"])
lists = re.findall(r'ids: \[([^\]]*)\]', sl)
ids = [i.strip().strip('"') for l in lists for i in l.split(",") if i.strip()]
ok("0340: every row of a short list is an action of the menu (" + ", ".join(i for i in ids if i not in actions) + ")", ids and all(i in actions for i in ids))
ok("0340: the moves: password and fingerprint in Security, earlier systems and firmware in Updates, the restarts and the health check in Fix a problem", '"sys:password", "shell:fingerprint"' in sl and '"shell:earlier", "panel:firmware"' in sl and '"sys:shell-restart", "sys:doctor"' in sl and "Lists.rows(root.list, Menu.items)" in lv)
ok("0340: two columns, the sections and the settings of the one chosen, shown as the arrow lands (Saman)", "id: secCol" in sv and "id: setCol" in sv and "root.sections[root.sec].tiles" in sv and "root.pick = 0" in sv and "root.pick = -1" in sv)
ok("0340: a chevron on a setting that opens a page of the menu, and on the section chosen", 'id.startsWith("page:") || id.startsWith("menu:")' in sv and "chevron: root.opensPage(modelData.id)" in sv and "chevron: root.sec === index" in sv)
ok("0340: a tile's word is the shell's own or none (no made-up value)", "1920" not in sv and '"Speakers"' not in sv and '"Up to date"' not in sv)
ok("0342: Esc closes, Backspace goes back, on System, Bar and the lists",
   all("Ui.launcherOpen = false" in f and "Qt.Key_Backspace" in f and "root.back()" in f for f in (sv, bv, lv)))
ok("0340: every row is a choice a screen reader names, selects and presses", "Accessible.role: Accessible.Button" in sr and "Accessible.selected: row.chosen" in sr and "Accessible.onPressAction: row.clicked()" in sr and "Accessible.onPressAction: root.openRow(row.modelData)" in lv)
ok("0340 review: Bar's arrows are the screen's edges in any language", "rtl" not in bv and 'root.place("left")' in bv)
ok("0340 review: the Themes word is the theme on the screen", "Appearance.choice.by_hour ? Appearance.showing : Appearance.choice.theme" in sv)
ok("0340 review: the row the keys are on is scrolled into sight", "function reveal()" in sv and "onAtChanged: Qt.callLater(root.reveal)" in sv)
ok("0340: a lit row is its soft fill alone, no line at its start (Saman)", "width: 3" not in sr and "row.lit && Ui.keysShown ? Theme.cursorFill" in sr)
ok("0340: System, Bar and the lists show no key hints at the foot (Saman)", all("KeyHints" not in f for f in (sv, bv, lv)))
ok("0340: Bar's header is its name alone (Saman)", "Click an edge" not in bv)
menu_pages = {os.path.basename(n): read("shell/launcher/" + n) for n in ["appearance/AppearanceView.qml", "defaults/DefaultsView.qml", "keyboard/KeyboardView.qml", "install/InstallView.qml", "clipboard/ClipboardView.qml", "emoji/EmojiView.qml", "symbols/SymbolsView.qml", "appearance/ThemeRoom.qml", "bar/BarView.qml", "system/SysListView.qml", "system/SystemView.qml"]}
ok("0340: no page of the menu has key hints at its foot (Saman: every page)", not [n for n, t in menu_pages.items() if "KeyHints" in t])
ok("0340: page headers are the name alone (Saman: every page)", "in the Simurvan menu" not in menu_pages["AppearanceView.qml"] and "The app that opens each kind of link" not in menu_pages["DefaultsView.qml"] and "Shift+Enter copies  " not in menu_pages["SymbolsView.qml"])
ui = read("shell/services/Ui.qml")
sh = read("shell/shell.qml")
ok("0340 review: back from a page System opened is System, however the menu opened; from elsewhere, home", 'Ui.menuFrom = "settings";' in sv and 'if (Ui.menuFrom === "settings" && Ui.menuPage !== "settings")' in L and 'property string menuFrom: ""' in ui and 'menuFrom = "";' in ui)
ok("0340 review: the IPC sets the page first, then the group, so a group opens its tab's page with the menu open too", sh.index("Ui.menuPage = group ? \"\" : page;") < sh.index("Ui.menuGroup = group ? page : \"\";") and 'Ui.menuGroup = "";\n            Ui.menuGroup = group ? page : "";' in sh)
ok("0340 review: the words erased on the System tab, System is back; no menu-page handler in the card (ADR 0342)", "function settleSystem()" in L and "Qt.callLater(win.settleSystem)" in L and "function onMenuPageChanged()" not in L)
ok("0340 review: typing on the strip leaves the page whole for the search", "else if (closePage)\n            Ui.menuPage = \"\";" in L)
ok("0340 review: the search folds as the menu's does and reads each action's words", ".import \"../../services/MenuText.js\" as MenuText" in sl and "MenuText.fold(s)" in sl and "(it ? it.words : \"\")" in sl)
ok("0340 review: Space on a section goes in; a lit list row stays in sight", "((enter || k === Qt.Key_Space) && root.pick < 0)" in sv and "(enter || k === Qt.Key_Space) && root.pick >= 0" in sv and "function reveal()" in lv)
ok("0185: no number radius in the new pages", not any(re.search(r'^\s*radius: [0-9]', f, re.M) for f in (sv, bv, lv, sr)))
print(f"shell system tab: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
