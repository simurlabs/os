#!/usr/bin/env bash
# The Simurvan menu's groups and the Appearance page (ADR 0195), read from
# the files themselves:
#  - the menu at rest is its groups, and every entry belongs to one;
#  - the page holds no choice of its own: it reads and keeps them through
#    `simurvan appearance` (services/Appearance.qml), never a file it opens;
#  - its accents are the backend's (appearance_panel.rs ACCENTS), dark and light;
#  - every backend flag the shell sends exists in the CLI;
#  - the page is built only while open, and every animation in the menu
#    stops with reduced motion;
#  - no row starts with an accent edge.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
root = sys.argv[1]
S = os.path.join(root, "shell")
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

menu = rd("shell/services/Menu.qml")
import json
try:
    actions = json.loads(rd("system/usr/share/simurvan/actions.json"))
except ValueError:
    actions = {"groups": [], "actions": []}
ok("the menu has its nine groups (ADR 0218: Update and System, Session part of System; ADR 0234: Install)", [g["id"] for g in actions["groups"]] == ["apps", "projects", "style", "setup", "switches", "tools", "install", "update", "system"] and "Actions.groups" in menu)
ok("every entry has a group", "function groupOf" in menu and "function inGroup" in menu)
ok("Appearance is a menu entry", any(a["id"] == "menu:appearance" and a.get("group") == "style" for a in actions["actions"]))

ap = rd("shell/services/Appearance.qml")
view = rd("shell/launcher/appearance/AppearanceView.qml")
ok("the shell reads the choice from the backend", '["simurvan", "appearance", "get"]' in ap)
ok("the shell keeps a choice through the backend", '["simurvan", "appearance", "set"]' in ap)
ok("By hour ticks the backend each minute", '["simurvan", "appearance", "tick"]' in ap and "interval: 60000" in ap)
ok("a change made elsewhere is watched, not polled", "appearance.json" in ap and "watchChanges: true" in ap)
ok("the page holds no choice of its own", not re.search(r'^\s*property (string|int|bool) (theme|accent|border|gaps|text|wallpaper|byHour)\b', view, re.M))
room = re.sub(r"\s+", " ", rd("shell/launcher/appearance/ThemeRoom.qml"))
themes_svc = re.sub(r"\s+", " ", rd("shell/services/Themes.qml"))
ok("every choice on the page goes through Appearance.set", view.count("Appearance.set(") >= 6 and themes_svc.count("Appearance.set(") >= 3 and "Appearance.set({ theme: name, by_hour: false })" in themes_svc)
ok("nothing on the page opens a file or a terminal", not re.search(r'xdg-open|foot|\.lua"|nvim|"code"', view + ap))

rs = rd("crates/simurvan-cli/src/appearance_panel.rs")
acc = dict((a, (d.upper(), l.upper())) for a, d, l in re.findall(r'\("([a-z]+)", "(#[0-9A-Fa-f]{6})", "(#[0-9A-Fa-f]{6})"\)', rs))
ok("the backend has six accents", len(acc) == 6)
qml = dict((a, (d.upper(), l.upper())) for a, d, l in re.findall(r'id: "([a-z]+)", title: "[^"]+", color: "(#[0-9A-Fa-f]{6})", light: "(#[0-9A-Fa-f]{6})"', room))
ok("the Themes room shows the backend's accents, dark and light (ADR 0251)", acc and qml == acc)
# ADR 0231: the page's theme squares are the backend's themes, by their
# names now (a square named by an earlier name showed it and previewed the
# first theme in its place).
blk = rs[rs.find("pub const THEMES"):]
themes_rs = re.findall(r'"([a-z]+)"', blk[:blk.find("];")])
# ADR 0251: the Themes room holds no list of its own: it reads the
# backend's, in the backend's order.
ok("the room's themes are the backend's, in its order", themes_rs and '["simurvan", "theme", "list", "--json"]' in themes_svc
   and "for name in appearance_panel::THEMES" in rd("crates/simurvan-cli/src/main.rs") and not re.search(r'id: "(night|sunset)", title:', view + room))

main = rd("crates/simurvan-cli/src/main.rs")
sent = set(re.findall(r'(--[a-z-]+)"', ap))
blk = main[main.find("enum AppearanceCmd"):]
blk = blk[:blk.find("\n}\n")]
known = set("--" + f.replace("_", "-") for f in re.findall(r'^\s+([a-z_]+): Option<', blk, re.M))
ok("the shell sends flags the CLI knows", sent and sent <= known)

la = rd("shell/launcher/Launcher.qml")
ok("the page is built only while open", re.search(r'Loader \{[^}]*active: Ui\.menuPage === "appearance"', la, re.S) is not None)
durs = re.findall(r'duration: ([^;}\n]+)', la)
# changed (ADR 0245): every duration is one of Theme's motion set, each 0
# with reduced motion, and the reveal is skipped (the card shown whole)
theme_qml = rd("shell/services/Theme.qml")
# The menu opens at once with or without reduced motion (ADR 0345): no
# reveal to guard; every other animation is in motionFast or motionSlow.
guarded = "id: reveal" not in la \
    and "readonly property int motionFast: reducedMotion ? 0 :" in theme_qml and "readonly property int motionSlow: reducedMotion ? 0 :" in theme_qml
ok("every animation in the menu stops with reduced motion", guarded and durs and all(d.strip() in ("Theme.motionFast", "Theme.motionSlow") for d in durs))
ok("rows glide one light, no accent edge", "highlight: Rectangle" in la and not re.search(r'width: [23]\s*;?\s*color: Theme\.accent', la))
ok("the wallpaper picture is decoded at the screen's size", "sourceSize.width: width" in rd("shell/bar/Wallpaper.qml"))

n = sum(1 for _ in fails)
print(f"shell appearance: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
