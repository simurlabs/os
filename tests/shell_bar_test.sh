#!/usr/bin/env bash
# The bar, its panels, their keys and the Simurvan menu (ADR 0185 to 0188),
# read from the files themselves:
#  - every panel has its page, and every bar cell opens a panel that exists;
#  - every key the shell shows (services/Shortcuts.qml) is a key Hyprland
#    binds (hypr/keys.lua) to that same panel, and every panel key bound is
#    shown;
#  - SUPER+Space opens the menu, with the launcher as the fallback when the
#    shell is not running; SUPER+/ opens the keys panel, never a file in a
#    terminal;
#  - nothing the person sees says MOD;
#  - square: no corner radius is a number in the shell's own QML, and a
#    theme's 0 is square (not taken for "unset").
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PASS=0 FAIL=0
check() {
    local name=$1; shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); echo "ok   $name"
    else FAIL=$((FAIL + 1)); echo "FAIL $name"; fi
}

S=$ROOT/shell
KEYS=$ROOT/system/usr/share/simurvan/hypr/keys.lua

python3 - "$S" "$KEYS" <<'PY'
import os, re, sys
shell, keys_lua = sys.argv[1], sys.argv[2]
fails = []
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if not cond:
        fails.append(name)

ui = open(os.path.join(shell, "services/Ui.qml")).read()
pages = re.search(r'readonly property var pages: \[([^\]]*)\]', ui).group(1)
pages = re.findall(r'"([a-z]+)"', pages)
ok("there are panels", len(pages) >= 10)
for p in pages:
    f = os.path.join(shell, "panels", p, p[0].upper() + p[1:] + "Page.qml")
    ok(f"0187: the {p} panel has its page", os.path.isfile(f))

# Each bar cell's page is a panel.
cells = []
for d in ("bar",):
    for name in os.listdir(os.path.join(shell, d)):
        if name.endswith(".qml"):
            cells += re.findall(r'^\s*page: "([a-z]+)"$', open(os.path.join(shell, d, name)).read(), re.M)
ok("0187: the bar has cells that open panels", len(cells) >= 6)
for c in cells:
    ok(f"0187: the bar's {c} cell opens a panel that exists", c in pages)
for need in ("wifi", "sound", "battery", "calendar", "display", "keyboard"):
    ok(f"0187: the bar has a cell for {need}", need in cells)
bt = open(os.path.join(shell, "bar/BluetoothCell.qml")).read()
ok("0187: the bar has a cell for bluetooth", 'page: "bluetooth"' in bt)

# Shown keys and bound keys are the same: both come from actions.json
# (ADR 0196); keys.lua binds every action's key from it.
import json
acts = json.load(open(os.path.join(shell, "..", "system/usr/share/simurvan/actions.json")))["actions"]
lua = open(keys_lua).read()
byid = {a["id"]: a for a in acts}
def chord_of(a):
    return " + ".join({"Esc": "Escape", ",": "comma", "/": "slash"}.get(k, k) for k in a["key"][1:])
ok("0196: keys.lua binds every action's key from actions.json",
   'json_chunk().read(root .. "/usr/share/simurvan/actions.json")' in lua and "hl.bind(key(a.bind), d" in lua)
ok("0196: Shortcuts reads its keys from actions.json", "Actions.panelKeys" in open(os.path.join(shell, "services/Shortcuts.qml")).read())
for page in pages:
    a = byid.get("panel:" + page)
    ok(f"0187: the {page} panel has a key", a is not None and "key" in a and a.get("do") == "shell:toggle " + page)
    if a and "key" in a:
        ok(f"0187: the key shown for {page} is bound to it ({chord_of(a)})", a.get("bind") == chord_of(a))
sp = byid.get("shell:launcher", {})
ok("0188: SUPER+Space opens the menu, the launcher when the shell is not there",
   sp.get("bind") == "Space" and sp.get("do") == "shell:launcher" and sp.get("fallback") == "launcher"
   and 'return run(panel .. " " .. call .. " || " .. fallback)' in lua
   and "shell(arg, simurvan.client .. apps[a.fallback])" in lua)
ok("0187: SUPER+/ opens the keys panel", byid.get("panel:keys", {}).get("bind") == "slash")
ok("0187: no key opens a file in a terminal", re.search(r'-e (less|nvim|vi|nano) /', lua) is None)
shellqml = open(os.path.join(shell, "shell.qml")).read()
ok("0188: the shell answers `launcher`", "function launcher(): void { Ui.launcher(); }" in shellqml)
# ADR 0333: on every screen, once the bar has drawn (shellRoot.rest).
ok("0188: the menu is made on every screen", re.search(r'Variants \{\s*model: shellRoot\.rest \? Quickshell\.screens : \[\]\s*Launcher \{\}', shellqml) is not None)

# SUPER, never MOD, where a person reads a key.
seen = []
for base, _, files in os.walk(shell):
    for n in files:
        if n.endswith(".qml") or n.endswith(".js"):
            t = open(os.path.join(base, n)).read()
            if re.search(r'\bMOD\b', t):
                seen.append(n)
ok("0187: no shell file says MOD (" + ", ".join(seen) + ")", not seen)
doc = open(os.path.join(shell, "..", "docs", "KEYBINDINGS.md")).read()
ok("0187: the keys document says SUPER, never MOD", re.search(r'\bMOD\b', doc) is None and "SUPER+Space" in doc)

# No setting sends anyone to another tool: no terminal program named in
# the shell's text (Wi-Fi enterprise is a form on the Wi-Fi page).
tools = []
for base, _, files in os.walk(shell):
    for n in files:
        if n.endswith(".qml") or n.endswith(".js"):
            if re.search(r'\b(nmtui|nmcli|bluetoothctl|wpa_cli)\b|"(less|nano|vim?)"|EDITOR', open(os.path.join(base, n)).read()):
                tools.append(n)
ok("0187: the shell names no terminal tool (" + ", ".join(tools) + ")", not tools)
page = open(os.path.join(shell, "panels/wifi/WifiPage.qml")).read()
ok("0187: Wi-Fi asks an enterprise network's user name itself",
   'id: userField' in page and 'identity: userField.text.trim()' in page)

# Bar mode and the switches (ADR 0190): nothing hides behind a panel.
bar = open(os.path.join(shell, "bar/Bar.qml")).read()
bt = open(os.path.join(shell, "bar/BluetoothCell.qml")).read()
letters = re.findall(r'^\s+letter: "([A-Z])"$', bar + bt, re.M)
dup = sorted({l for l in letters if letters.count(l) > 1})
ok("0190: every bar letter is its own (" + ", ".join(dup) + ")", letters and not dup)
for name, need in (("do not disturb", "Status.setDnd(!Status.dnd)"), ("night light", "Status.setNightLight(!Status.nightLight)"),
                   ("keep awake", "Toggles.toggleKeepAwake()"), ("microphone", "Toggles.toggleMic()"),
                   ("screenshot", "Toggles.screenshot(false)"), ("recording", "Toggles.toggleRecord()")):
    ok("0190: the bar has its " + name + " switch", need in bar)
ui = open(os.path.join(shell, "services/Ui.qml")).read()
ok("0190: no quick settings panel (the bar shows it all)", '"quick"' not in ui and not os.path.exists(os.path.join(shell, "panels/quick/QuickPage.qml")))
ok("0190: SUPER+X is bar mode", byid.get("shell:barmode", {}).get("bind") == "X" and byid["shell:barmode"].get("do") == "shell:barmode" and "function barmode()" in open(os.path.join(shell, "shell.qml")).read())
# changed (ADR 0227): layouts are added in the menu's Keyboard, not on the
# bar's panel.
kp = open(os.path.join(shell, "launcher/keyboard/KeyboardView.qml")).read()
kb = open(os.path.join(shell, "services/Keyboard.qml")).read()
ok("0190: layouts are added in the menu's Keyboard through simurvan keyboard set",
   '["simurvan", "keyboard", "set"]' in kb and "Keyboard.add(" in kp and "namesFa" not in kb)

# The switch key never takes a key the desktop uses (SUPER+Space is the menu).
ok("0190: no layout switch on SUPER+Space", "win_space_toggle" not in kp)

# The bar on the top or the bottom (ADR 0191): dragged, by key or the
# menu, kept across restarts; what opens from it opens on its side.
ok("0191, 0282: the bar follows its edge, any of the four", 'anchors.top: Ui.barEdge !== "bottom"' in bar and 'anchors.left: Ui.barEdge !== "right"' in bar and "implicitWidth: vertical ? thickness + inset : 0" in bar)
ok("0191, 0282: a drag of the bar moves it, with a ghost on the edge nearest the pointer",
   "Ui.setBarEdge(target)" in bar and 'namespace: "simurvan-bar-ghost"' in bar and "BarOrder.edgeAt(" in bar)
# ADR 0282: some compositors stop sending the pointer to the bar once it
# leaves it while a button is held; the ghost follows it itself and ends the
# drag on the release it sees, the first move with the button up, or a click.
ok("0282: the ghost takes the pointer and finishes the drag itself",
   "hoverEnabled: true" in bar.split('namespace: "simurvan-bar-ghost"')[1].split("// ----")[0]
   and "!(m.buttons & Qt.LeftButton)" in bar and "barDrag.commit()" in bar and "Keys.onEscapePressed: barDrag.cancel()" in bar
   and "mask: Region {}" not in bar.split('namespace: "simurvan-bar-ghost"')[1].split("// ----")[0])
ok("0191: the edge is kept in the state folder", "/simurvan/bar.json" in ui and "barStore.setText(" in ui)
for n in ("components/BarTip.qml", "bar/TrayMenu.qml"):
    ok("0191, 0282: " + n + " opens toward the desktop from any edge", "anchor.edges: Ui.barInward" in open(os.path.join(shell, n)).read())
pq = open(os.path.join(shell, "panels/Panel.qml")).read()
ok("0191, 0282: panels open on the bar's side, beside it on a side", "Ui.barOnTop ? barHeight + 8" in pq and 'Ui.barEdge === "left" ? barHeight + 8 : w - width - barHeight - 8' in pq)

# A calm bar (ADR 0192): at rest only what matters now, bar mode
# unfolds the rest; the open panel's cell is tinted, with no line (ADR 0367).
ok("0192: bar mode unfolds the bar", "readonly property bool full: Ui.barMode" in bar)
ok("0192: switches show at rest only when on", "visible: win.full || Status.nightLight" in bar and "visible: win.full || Toggles.keepAwake" in bar)
ok("0192: the display cell is always there and opens the display panel",
   'name: "monitor"' in bar and 'letter: "D"\n            page: "display"' in bar)
dp = open(os.path.join(shell, "panels/display/DisplayPage.qml")).read()
ok("0192, 0337: the Display panel holds the screens' scale (a stepper), resolution and rate, and sets a layout", '"monitors", "set"' in dp and "component StepRow" in dp and 'title: "Resolution"' in dp)
ok("0192: no separate Monitors panel or key",
   '"monitor"' not in ui.split("pages:")[1].split("\n")[0] and "toggle monitor" not in open(keys_lua).read() and "panel:monitor" not in open(os.path.join(shell, "services/Menu.qml")).read())
cell = open(os.path.join(shell, "components/BarCell.qml")).read()
face = open(os.path.join(shell, "components/CellFace.qml")).read()
ok("0192, 0256, 0367: the lit cell is tinted, with no line (Saman: none on a clicked icon)", "CellFace {" in cell and "open: root.lit" in cell and "threadLine" not in face and "threaded" not in cell + face)

# The Simurgh launcher and the bar's height (ADR 0239; 32 px since ADR 0347).
ok("0239: the launcher is the Simurgh in the theme's accent, still named Launcher for a screen reader",
   re.search(r"SimurghMark \{[^}]*color: Theme\.accent", bar) is not None and 'Accessible.name: "Launcher"' in bar and '"layout-grid"' not in bar)
mark = open(os.path.join(shell, "components/SimurghMark.qml")).read()
ok("0239: the mark is a Shape filled in its colour from the generated path, never an image or a shader effect",
   "fillColor: root.color" in mark and "PathSvg { path: Mark.path }" in mark and "Image" not in mark and "MultiEffect" not in mark)
import json, subprocess
fresh = subprocess.run([sys.executable, os.path.join(os.path.dirname(shell), "packaging/simurgh/mark.py"), "check"], capture_output=True)
ok("0239: SimurghMark.js is the logo's bird (packaging/simurgh/mark.py check)", fresh.returncode == 0)
settings = json.load(open(os.path.join(shell, "settings/bar.json")))
ok("0239, 0347: the bar section's height is 32", settings.get("height") == 32)
falls = []
for base, _, files in os.walk(shell):
    for n in files:
        if n.endswith(".qml"):
            t = open(os.path.join(base, n)).read()
            falls += [(n, v) for v in re.findall(r"Layers\.bar\.height \|\| (\d+)", t)]
            if n in ("BarCell.qml", "Tray.qml"):
                falls += [(n, v) for v in re.findall(r"parent \? parent\.height : (\d+)", t)]
ok("0239, 0347: every fallback for the bar's height is 32 (" + ", ".join(f"{n} {v}" for n, v in falls if v != "32") + ")",
   len(falls) >= 4 and all(v == "32" for _, v in falls))
# The open panel and the toasts read the bar's reach (thickness and inset,
# ADR 0377), whose thickness falls back to 32 in Ui.qml.
ok("0377: the panel and the toasts keep clear of Ui.barReach, which counts from the 32 px fallback",
   all("readonly property int barHeight: Ui.barReach" in open(os.path.join(shell, f)).read() for f in ("panels/Panel.qml", "bar/Toasts.qml")))
ok("0239: the OSD keeps 16 px clear of the bar, whatever its height and however far it stands off the edge (ADR 0377)", "Ui.barReach + 16" in open(os.path.join(shell, "bar/Osd.qml")).read())

# The OSD (ADR 0193): sound, microphone, brightness, layout; on the
# screen in use, on the bar's side, taking no input, quiet at start.
osd_p = os.path.join(shell, "bar/Osd.qml")
osd = open(osd_p).read() if os.path.exists(osd_p) else ""
ok("0193: the OSD is made on every screen", "Osd {}" in open(os.path.join(shell, "shell.qml")).read())
ok("0193: the OSD takes no input and stays quiet at start", "mask: Region {}" in osd and "win.ready = true" in osd)
ok("0193: the OSD follows sound, mic, brightness and layout",
   all(k in osd for k in ("onVolChanged", "onMicMutedChanged", "onBrightnessChanged", "onCurrentShortChanged")))
ok("0193: the OSD shows on the bar's side", "anchors.top: Ui.barOnTop" in osd)

# English everywhere (ADR 0190, Saman 2026-12-16): no Persian words in
# the shell's text; only the optional Solar Hijri date (Clock.qml, off by
# default, ADR 0138) writes Persian.
fa = []
for base, _, files in os.walk(shell):
    if os.path.basename(base) == "greeter":
        continue
    for n in files:
        if (n.endswith(".qml") or n.endswith(".js")) and n != "Clock.qml":
            if re.search(r'[\u0600-\u06FF]', open(os.path.join(base, n), encoding="utf-8").read()):
                fa.append(n)
ok("0190: the shell's text is English (" + ", ".join(fa) + ")", not fa)

# Square (ADR 0185).
literal = []
allowed = {"BatteryIcon.qml", "Light.qml"}
for base, _, files in os.walk(shell):
    if os.path.basename(base) == "greeter":
        continue
    for n in files:
        if n.endswith(".qml") and n not in allowed:
            for i, line in enumerate(open(os.path.join(base, n)), 1):
                if re.match(r'\s*radius: [0-9]', line):
                    literal.append(f"{n}:{i}")
ok("0185: no radius in the shell is a number (" + ", ".join(literal) + ")", not literal)
theme = open(os.path.join(shell, "services/Theme.qml")).read()
ok("0185: a theme's radius 0 is square, never the old 14",
   "radius_window) ?? 0" in theme and "radius_control) ?? 0" in theme and "|| 14" not in theme and "|| 10" not in theme)
ok("0231: the shell's fallback theme is the default, Sunset", 'themes/sunset.json"' in theme)

# ADR 0231: the theme names its picture, and the desktop shows it when no
# picture was chosen; the chosen one still wins, and the colour stays under.
wp = open(os.path.join(shell, "bar/Wallpaper.qml")).read()
ok("0231: Theme.qml reads the theme's picture", 'property string wallpaper: data.wallpaper || ""' in theme)
ok("0231: the desktop's picture is the chosen one, else the theme's (ADR 0415: never another theme's)",
   "Appearance.picture" in wp and 'readonly property string picture: Logic.picture(root.wallpaper, Theme.data.name || "", Theme.wallpaper' in open(os.path.join(shell, "services/Appearance.qml")).read())
ok("0231: the theme's colour is still the first frame", "color: shown ? Theme.base" in wp)
ok("0231: the picture's fade follows reduced motion", "Theme.reducedMotion ||" in open(os.path.join(shell, "bar/WallpaperPicture.qml")).read())

sys.exit(1 if fails else 0)
PY
rc=$?
check "the bar, panels, keys and menu agree (python, exit $rc)" test "$rc" -eq 0

# The theme's 0 under Qt: `||` takes it for unset, `??` keeps it.
if command -v node >/dev/null; then
    check "0185: 0 ?? 14 is 0 (and 0 || 14 was 14)" node -e 'const d={radius_window:0}; process.exit((d.radius_window ?? 14) === 0 && (d.radius_window || 14) === 14 ? 0 : 1)'
fi

echo "shell bar: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
