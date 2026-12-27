#!/usr/bin/env bash
# System, the menu's settings tab (ADR 0340), as the files have it: the tab
# is named System and its grid is a page of the card; every tile opens a
# page of the menu or one of its actions that exists; Bar, Security,
# Updates and Fix a problem are pages of System that go back to it; the
# words typed in System's search go to the menu's search, and with them
# gone the grid comes back. The keys are driven in tests/system_keys_test.sh.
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
sv = read("shell/launcher/SystemView.qml")
bv = read("shell/launcher/BarView.qml")
lv = read("shell/launcher/SysListView.qml")
menu = read("shell/services/Menu.qml")
actions = {a["id"] for a in json.loads(read("system/usr/share/simurvan/actions.json"))["actions"]}

ok("0340: the tab is named System", '{ id: "settings", title: "System"' in mt)
ok("0340: the System tab is its grid, a page of the card", 'if (id === "settings" && Ui.menuPage === "")' in L and 'if (win.tab === "settings" && Ui.menuPage === "")' in L)
ok("0340: back from System is home, as from Install", 'win.tab === "install" || win.tab === "settings"' in L)
ok("0340: the card loads System, Bar and the short lists on this screen only",
   all(f'active: {c} && win.onThisScreen' in L for c in ['Ui.menuPage === "settings"', 'Ui.menuPage === "bar"', 'Ui.menuPage.startsWith("syslist:")']))
ok("0340: a page of System goes back to System", L.count('onBack: Ui.menuPage = "settings"') == 2)
ok("0340: the keys of a page reach it", 'Ui.menuPage === "settings" ? systemView.item' in L and 'Ui.menuPage === "bar" ? barView.item' in L and 'startsWith("syslist:") ? sysListView.item' in L)
ok("0340: System's words go to the menu's search; with none the grid is back",
   "function searchSettings(words)" in L and "onSearch: words => win.searchSettings(words)" in L and 'if (text === "" && win.open && win.tab === "settings" && Ui.menuPage === "")' in L)
ok("0340: Menu opens an action by its id", "function openId(id)" in menu and "items.find(it => it.id === id)" in menu)

tiles = re.findall(r'id: "([a-z]+:[a-z:-]+)"', sv)
pages = [t for t in tiles if t.startswith("page:")]
acts = [t for t in tiles if not t.startswith("page:")]
ok("0340: seventeen tiles in five sections (" + str(len(tiles)) + ")", len(tiles) == 17 and sv.count("title: \"") >= 22)
ok("0340: every tile that is not a page is an action of the menu (" + ", ".join(a for a in acts if a not in actions) + ")", all(a in actions for a in acts))
ok("0340: the pages are Bar and the three short lists", sorted(pages) == ["page:bar", "page:syslist:fix", "page:syslist:security", "page:syslist:updates"])
lists = re.findall(r'ids: \[([^\]]*)\]', lv)
ids = [i.strip().strip('"') for l in lists for i in l.split(",") if i.strip()]
ok("0340: every row of a short list is an action of the menu (" + ", ".join(i for i in ids if i not in actions) + ")", ids and all(i in actions for i in ids))
ok("0340: the moves: password and fingerprint in Security, earlier systems and firmware in Updates, the restarts and the health check in Fix a problem",
   '"sys:password", "shell:fingerprint"' in lv and '"shell:earlier", "panel:firmware"' in lv and '"sys:shell-restart", "sys:doctor"' in lv)
ok("0340: each section is a column, side by side (Saman)", "Row {" in sv and "readonly property real colWidth" in sv and "function horizontal(d)" in sv and "root.keepRow" in sv)
ok("0340: a chevron on a tile that opens a page of the menu", 'startsWith("page:") || tile.modelData.id.startsWith("menu:")' in sv and "visible: tile.page" in sv)
ok("0340: a tile's word is the shell's own or none (no made-up value)", "1920" not in sv and '"Speakers"' not in sv and '"Up to date"' not in sv)
ok("0342: Esc closes, Backspace goes back, on System, Bar and the lists",
   all("Ui.launcherOpen = false" in f and "Qt.Key_Backspace" in f and "root.back()" in f for f in (sv, bv, lv)))
ok("0340: every tile and row is a choice a screen reader names and presses",
   "Accessible.role: Accessible.Button" in sv and "Accessible.onPressAction: root.open(tile.modelData.id)" in sv and "Accessible.onPressAction: Menu.open(row.modelData)" in lv)
ok("0185: no number radius in the new pages", not any(re.search(r'^\s*radius: [0-9]', f, re.M) for f in (sv, bv, lv)))
print(f"shell system tab: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
