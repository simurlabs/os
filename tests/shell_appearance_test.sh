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
# ADR 0378: the page keeps no copy; it shows what `appearance get` sends.
# ADR 0404: the accents are on the Appearance page, no longer in the room.
vw = re.sub(r"\s+", " ", view)
ok("the Appearance page shows the backend's accents, dark and light (ADR 0378, 0404)",
   acc and not re.search(r'#[0-9A-Fa-f]{6}', view + room) and ").map(a => ({ id: a.id" in vw and "(Appearance.accents || [])" in vw and "color: Theme.dark ? a.dark : a.light" in vw
   and "root.accents = j.accents || []" in ap and "accents: ACCENTS" in rs and "Accent { id, dark, light }" in rs)
# ADR 0231: the page's theme squares are the backend's themes, by their
# names now (a square named by an earlier name showed it and previewed the
# first theme in its place).
lib = rd("crates/simurvan-theme/src/lib.rs")
blk = lib[lib.find("pub const ROOM_ORDER"):]
themes_rs = re.findall(r'"([a-z]+)"', blk[:blk.find("];")])
# ADR 0251, 0418: the Themes room holds no list of its own: it reads the
# backend's, in the backend's order, and the backend's is the one list of
# every theme (Roots::names), the page's built-in ones its ROOM_ORDER.
ok("the room's themes are the backend's, in its order", themes_rs and '["simurvan", "theme", "list", "--json", "--watch"]' in themes_svc
   and "let names = roots.names();" in rd("crates/simurvan-cli/src/theme_list.rs")
   and "pub const THEMES: [&str; 10] = simurvan_theme::ROOM_ORDER;" in rs
   and not re.search(r'id: "(night|sunset)", title:', view + room))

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
_hl = re.search(r"highlight: (?:Rectangle|Item) \{(.*?)\n                    \}", la, re.S)
ok("rows glide one light, no accent edge", _hl is not None and "color: Theme.cursorFill" in _hl.group(1) and "border.color: Theme.cursorEdge" in _hl.group(1) and not re.search(r'width: [23]\s*;?\s*color: Theme\.accent', la))
ok("the wallpaper picture is decoded at the screen's size", "WallpaperPicture {" in rd("shell/bar/Wallpaper.qml") and "img.sourceSize = Qt.size(Math.max(1, Math.round(root.width)), Math.max(1, Math.round(root.height)));" in rd("shell/bar/WallpaperPicture.qml"))

# ---- ADR 0371: Glass and Rounded corners, two switches
surf = rd("shell/components/Surface.qml")
card = rd("shell/components/Card.qml")
bar = rd("shell/bar/Bar.qml")
osd = rd("shell/bar/Osd.qml")
toasts = rd("shell/bar/Toasts.qml")
live = rd("shell/services/LiveSettings.qml")
mt = rd("shell/services/MenuText.js")
sysv = rd("shell/launcher/system/SystemView.qml")
ok("0371: the page has the two switches, each kept through Appearance.set",
   'title: "Glass"' in view and 'title: "Rounded corners"' in view
   and "Appearance.set({ glass: !root.glass })" in view and "Appearance.set({ rounded: !root.rounded })" in view)
ok("0371: Glass is dimmed and says why where the desktop cannot blur", 'note: Appearance.glassHere ? "" : "Needs a GPU"' in view and "usable: Appearance.glassHere" in view)
ok("0371: the picture shows both before they are kept", view.count("radius: root.rounded ? Math.round(Appearance.cornerSize * shot.k) : 0") == 2 and view.count("root.glass && Appearance.glassHere") >= 3)
ok("0371: the shell sends --glass and --rounded as on and off", 'glass: "--glass", rounded: "--rounded"' in ap and 'k === "glass" || k === "rounded"' in ap)
ok("0371: the picture's radius is the backend's, read with the choice", "root.cornerSize = j.corner" in ap and "pub const ROUNDING: u8 = 12;" in rs and "corner: ROUNDING" in rs)
ok("0371: Glass shows only where the backend says the desktop blurs", "root.glassHere = j.glass_here !== false" in ap and "readonly property bool glass: choice.glass === true && glassHere" in ap)
# ADR 0378: the opacity is the theme crate's, read from the theme file.
lib = rd("crates/simurvan-theme/src/lib.rs")
ok("0371, 0378: a glass surface is the theme file's opacity, over the blur's threshold (ignore_alpha 0.4)",
   "Qt.alpha(c, Theme.glassOpacity)" in ap and "readonly property real glassOpacity: data.glass_opacity ?? 1" in theme_qml
   and view.count("Qt.alpha(root.t.surface, Theme.glassOpacity)") == 2 and not re.search(r"0\.7 : 0\.78", ap + view)
   and "pub const GLASS_SHELL_DARK: f64 = 0.85;" in lib and "pub const GLASS_SHELL_LIGHT: f64 = 0.93;" in lib and "ignore_alpha = 0.4" in rs)
ok("0371: the menu, the panels, the bar, the notice and the notifications wear both",
   "color: Appearance.glassy(root.fill)" in surf and surf.count("radius: Theme.radiusOuter") == 2
   and "color: Appearance.glassy(Theme.surface)" in bar and "radius: Theme.radiusOuter" in osd and "Appearance.glassy(Theme.surface)" in osd
   and toasts.count("radius: Theme.radiusOuter") == 4 and "property real radius: Theme.radiusWindow" in card)
theme = rd("shell/services/Theme.qml")
ok("0371: the shell is flat and square, hovers and fields too, unless Rounded corners puts the windows' radius in the theme file",
   "readonly property bool rounded: radiusWindow > 0" in theme and "readonly property int radiusOuter: radiusWindow" in theme
   and "readonly property int radiusInner: rounded ? Math.min(12, radiusWindow) : 0" in theme and "readonly property int radiusPill: rounded ? 999 : 0" in theme
   and "t.shape.radius_window = ROUNDING;" in rs and "t.shape.radius_control = ROUNDING_CONTROL;" in rs
   and not re.search(r'radius: Theme\.radius(Inner|Small) \+', "".join(rd(os.path.join(dp, f)[len(root) + 1:]) for dp, _, fs in os.walk(S) for f in fs if f.endswith(".qml"))))
ok("0371: a field, a chip and a tab are capsules only with Rounded corners", la.count("radius: Math.min(height / 2, Theme.radiusPill)") == 2
   and "radius: Math.min(height / 2, Theme.radiusPill)" in rd("shell/launcher/install/InstallView.qml") and "radius: height / 2" not in rd("shell/components/SliderBubble.qml"))
ok("0371: a glass surface's shadow stays under the blur's threshold, so no halo is frosted", "Theme.dark ? (Appearance.glass ? 0.45 : 0.8) : 0.24" in surf)
ok("0371: a read begun before a change never shows its old choice, and a read asked for meanwhile is made again", "onRunningChanged: if (running) root.readAt = root.changes" in ap
   and "root.readAt === root.changes) root.choice" in ap and "if (getter.running) root.readAgain = true;" in ap and "root.changes++;" in ap)
ok("0371: a theme tried on keeps Rounded corners' radii from the applied file, only while Rounded corners is on",
   'if (Appearance.choice.rounded === true && now.shape)' in rd("shell/services/Themes.qml") and '["radius_window", "radius_control", "window_rounding"]' in rd("shell/services/Themes.qml"))
ok("0371: the menu's strip of tabs follows the card's corners on either side", "topLeftRadius: Ui.rightToLeft ? 0 : Theme.radiusOuter" in la and "topRightRadius: Ui.rightToLeft ? Theme.radiusOuter : 0" in la)
layers = re.search(r'GLASS_LAYERS: &str = "\^simurvan-\(([a-z|]+)\)\$"', rs)
spaces = set(re.findall(r'WlrLayershell\.namespace: "simurvan-([a-z-]+)"', "".join(open(os.path.join(dp, f), encoding="utf-8").read() for d in ("bar", "launcher", "panels") for dp, _, fs in os.walk(os.path.join(S, d)) for f in fs if f.endswith(".qml"))))
ok("0371: every layer Glass blurs is one the shell has (" + (layers.group(1) if layers else "none") + ")", layers is not None and set(layers.group(1).split("|")) <= spaces and {"island", "menu", "panel", "identify"} <= set(layers.group(1).split("|")))
ok("0371: both are switches the menu finds and flips, and plain words set them",
   all(any(a["id"] == i and a.get("group") == "style" for a in actions["actions"]) for i in ("toggle:glass", "toggle:rounded"))
   and '"toggle:glass": { kind: "toggle", what: "glass"' in mt and '["rounded corners", "toggle:rounded"]' in mt
   and 'if (c.what === "glass") return f.glass === true;' in mt and "Appearance.set({ glass: value })" in live and "Appearance.set({ rounded: value })" in live
   and '"toggle:glass", "toggle:rounded"' in live and 'name === "glass" || name === "rounded"' in menu)
ok("0371: Settings, Look holds both, flipped where they stand", 'id: "toggle:glass"' in sysv and 'id: "toggle:rounded"' in sysv and "LiveSettings.flip(id.slice(7))" in sysv)
ok("ADR 0371: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0371-glass-and-rounded-corners.md")) and "0371-glass-and-rounded-corners.md" in rd("docs/adr/README.md"))

n = sum(1 for _ in fails)
print(f"shell appearance: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
