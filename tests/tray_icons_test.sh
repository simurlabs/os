#!/usr/bin/env bash
# ADR 0376: the tray never draws the missing-icon checkerboard (an icon
# name the theme lacks falls back to the app's desktop entry, then to any
# program's icon), and a one-colour "panel" icon (white or black lines, as
# Telegram's) is drawn in the theme's text colour so it is seen on a light
# bar and a dark one; a coloured icon keeps its colours.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
fail=0
node - "$ROOT/shell/components/TrayLook.js" <<'JS' || fail=1
const fs = require("fs");
const src = fs.readFileSync(process.argv[2], "utf8").replace(/^\.pragma library\s*/m, "");
const T = new Function(src + "\nreturn { themeName, ownFolder, pick, oneColour, checkerboard, fitIn };")();
let passed = 0, failed = 0;
function ok(name, cond) { console.log((cond ? "ok   " : "FAIL ") + name); cond ? passed++ : failed++; }
const theme = new Set(["telegram", "org.kde.elisa", "application-x-executable"]);
const has = n => theme.has(n);
const path = n => "image://icon/" + n;
ok("a theme name is read from Quickshell's source", T.themeName("image://icon/telegram") === "telegram" && T.themeName("image://icon/elisa?path=/opt/x") === "elisa" && T.themeName("image://service.sni/a/1") === "");
ok("a name the theme has is drawn as it is", T.pick("image://icon/telegram", has, "", path) === "image://icon/telegram");
ok("a name it lacks falls to the desktop entry's icon (Elisa)", T.pick("image://icon/elisa", has, "org.kde.elisa", path) === "image://icon/org.kde.elisa");
ok("with no entry either, any program's icon, never the checkerboard", T.pick("image://icon/nothing", has, "", path) === "image://icon/application-x-executable" && T.pick("image://icon/nothing", has, "missing-too", path) === "image://icon/application-x-executable");
ok("an icon in the app's own folder is left to Quickshell", T.pick("image://icon/elisa?path=/opt/e", has, "", path) === "image://icon/elisa?path=/opt/e");
ok("a picture the app sent is kept", T.pick("image://service.sni/x/3", has, "", path) === "image://service.sni/x/3");
ok("no source at all: any program's icon", T.pick("", has, "", path) === "image://icon/application-x-executable");
function px(list) { const d = []; for (const [r, g, b, a] of list) d.push(r, g, b, a); return d; }
const white = px(Array(40).fill([250, 250, 250, 255]).concat(Array(40).fill([0, 0, 0, 0])));
const black = px(Array(40).fill([10, 10, 12, 255]));
const logo = px(Array(20).fill([42, 171, 238, 255]).concat(Array(20).fill([255, 255, 255, 255])));
const bw = px(Array(20).fill([0, 0, 0, 255]).concat(Array(20).fill([255, 255, 255, 255])));
const red = px(Array(30).fill([220, 30, 30, 255]));
const soft = px(Array(30).fill([240, 240, 240, 255]).concat(Array(10).fill([200, 200, 200, 120])));
ok("a white panel icon is one colour (Telegram's)", T.oneColour(white));
ok("a black one too", T.oneColour(black));
ok("its soft edges do not make it two", T.oneColour(soft));
ok("a coloured logo keeps its colours", !T.oneColour(logo));
ok("a red alert keeps its red", !T.oneColour(red));
ok("black on white keeps its drawing", !T.oneColour(bw));
const badge = px(Array(200).fill([10, 10, 10, 255]).concat(Array(8).fill([220, 30, 30, 255])));
ok("a small red badge on a grey icon keeps the icon's colours (CodeRabbit on #459)", !T.oneColour(badge));
ok("a few stray coloured pixels in a big icon do not stop the tint", T.oneColour(px(Array(400).fill([240, 240, 240, 255]).concat([[230, 200, 200, 255]]))));
ok("an empty or blank image is left alone", !T.oneColour([]) && !T.oneColour(px(Array(10).fill([0, 0, 0, 0]))));
function checker(n) { const d = []; for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) d.push(((x >> 2) + (y >> 2)) % 2 ? [208, 32, 208, 255] : [16, 16, 16, 255]); return px(d); }
ok("Quickshell's checkerboard is known by its pixels", T.checkerboard(checker(16), 16, 16) && T.checkerboard(checker(22), 22, 22));
ok("a black icon is not the checkerboard, nor a magenta logo", !T.checkerboard(px(Array(256).fill([10, 10, 12, 255])), 16, 16) && !T.checkerboard(px(Array(256).fill([220, 40, 220, 255])), 16, 16));
function bands(n, vertical) { const d = []; for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) d.push(((vertical ? x : y) < n / 2) ? [208, 32, 208, 255] : [16, 16, 16, 255]); return px(d); }
ok("magenta and black bands keep the icon (CodeRabbit on #459)", !T.checkerboard(bands(22, true), 22, 22) && !T.checkerboard(bands(22, false), 22, 22));
ok("with no size given nothing is called a checkerboard", !T.checkerboard(checker(16)));
function blended(n) { const d = []; for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) { const edge = x % 8 === 0 || y % 8 === 0; d.push(edge ? [110, 25, 110, 255] : ((x >> 3) + (y >> 3)) % 2 ? [208, 32, 208, 255] : [16, 16, 16, 255]); } return px(d); }
ok("a scaled checkerboard, blended where squares meet, is still known", T.checkerboard(blended(32), 32, 32));
ok("a picture is fitted to its shape, centred", JSON.stringify(T.fitIn(22, 11, 20, 20)) === JSON.stringify([0, 5, 20, 10]) && JSON.stringify(T.fitIn(10, 10, 20, 20)) === JSON.stringify([0, 0, 20, 20]));
console.log(`tray look: ${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
JS
python3 - "$ROOT" <<'PY' || fail=1
import os, sys
root = sys.argv[1]
rd = lambda p: open(os.path.join(root, p), encoding="utf-8").read()
tray, icon = rd("shell/bar/Tray.qml"), rd("shell/components/TrayIcon.qml")
checks = [
    ("the tray draws each icon through TrayIcon, with who sent it", "TrayIcon {" in tray and "appId: cell.modelData.id" in tray and "IconImage" not in tray),
    ("TrayIcon picks a source that is never the checkerboard", "TrayLook.pick(root.sourceMissing ? \"\" : root.source, n => Quickshell.iconPath(n, true) !== \"\"" in icon),
    ("it finds the desktop entry by the item's id, its icon name, its title", "DesktopEntries.heuristicLookup(key)" in icon and "[root.appId, name, root.title]" in icon),
    ("a one-colour icon is painted in the text colour by the canvas, no shader effect (the software renderer draws none)",
     'ctx.globalCompositeOperation = "source-in"' in icon and "readonly property color ink: Theme.text" in icon and "MultiEffect" not in icon and "ShaderEffect" not in icon and "QtQuick.Effects" not in icon),
    ("its pixels are read whole at the window's scale (at 200 % a w x h read saw a quarter)", "ctx.getImageData(0, 0, Math.max(1, Math.round(w * d)), Math.max(1, Math.round(h * d)))" in icon and "root.QsWindow.window" in icon and "TrayLook.checkerboard(px, read.width, read.height)" in icon),
    ("a change of the window's scale paints and reads the icon again (CodeRabbit on #459)", "readonly property real windowRatio:" in icon and "onWindowRatioChanged: tint.requestPaint()" in icon and "const d = root.windowRatio;" in icon),
    ("it is painted again when the theme's text colour changes", "onInkChanged: tint.requestPaint()" in icon),
    ("the desktop entry is looked up again once the entries are scanned", "DesktopEntries.applications.values.length" in icon),
    ("the icon is read once per source, never per frame", "onShownChanged" in icon and "Timer" not in icon and "requestAnimationFrame" not in icon),
    ("the canvas stays paintable (never hidden)", "visible: false" not in icon and "visible: root.oneColour\n        property string reading" not in icon),
    ("the picture read before is let go when the icon changes", "tint.unloadImage(tint.reading)" in icon),
    ("what was drawn for the icon before is cleared at once", "tint.reading = root.shown;\n            // Clear what was drawn for the icon before at once.\n            tint.requestPaint();" in icon),
    ("the shape is painted kept to its proportions", "TrayLook.fitIn(" in icon and "ctx.drawImage(tint.reading, r[0], r[1], r[2], r[3])" in icon),
    ("only an icon name can be taken for the checkerboard; a picture the app sent is drawn as sent (Greptile on #459)", "property bool mayBePlaceholder: TrayLook.themeName(root.source) !== \"\"" in icon and "root.mayBePlaceholder && TrayLook.checkerboard(" in icon),
    ("a source that drew the checkerboard after all falls to the fallbacks, painted again after this paint", "TrayLook.checkerboard(px, read.width, read.height)" in icon and "Qt.callLater(tint.requestPaint)" in icon and "root.sourceMissing ? \"\" : root.source" in icon),
]
p = 0
for name, cond in checks:
    print(("ok   " if cond else "FAIL ") + name)
    p += cond
print(f"tray icon: {p} passed, {len(checks) - p} failed")
sys.exit(0 if p == len(checks) else 1)
PY
exit $fail
