#!/usr/bin/env bash
# The bar's five looks (ADR 0377): Strip, Float, Island, Capsule and Bare.
# BarOrder.js's style, inset, curve, packed, pieces and span run with node;
# the rest is read from the files: the choice kept in the user's layer of
# the bar section, the bar standing off its edge, the pieces behind the
# cells, the shade on a bare bar, the Bar page's five pictures, the menu's
# five rows, and nothing in the bar that is a layer or an effect.
#
#   tests/shell_bar_styles_test.sh [REPO_ROOT]
set -uo pipefail
ROOT=$(cd "${1:-$(dirname "$0")/..}" && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
root = sys.argv[1]
fails = 0
def rd(p):
    return open(os.path.join(root, p), encoding="utf-8").read()
def ok(name, cond):
    global fails
    print(("ok   " if cond else "FAIL ") + name)
    fails += not cond

def node(lib, names, body):
    src = os.path.join(root, lib)
    prog = '''
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\\.pragma.*$/m, "");
const m = {}; new Function("exports", src + "\\n;''' + "".join("exports.%s = (typeof %s !== 'undefined') ? %s : undefined;" % (n, n, n) for n in names) + '''")(m);
const out = (function () { ''' + body + ''' })();
console.log(JSON.stringify(out));
'''
    r = subprocess.run(["node", "-e", prog, src], capture_output=True, text=True)
    try:
        return json.loads(r.stdout)
    except Exception:
        return {"error": (r.stderr or r.stdout)[-300:]}

j = node("shell/services/BarOrder.js", ["styles", "style", "inset", "curve", "packed", "pieces", "span", "layout", "defaults"], '''
if (!m.style || !m.packed || !m.pieces || !m.span) return { error: "no style functions" };
const order = { start: ["a", "b"], center: ["clock"], end: ["c", "d"] };
const sizes = { a: 32, b: 100, clock: 120, c: 40, d: 40 };
const cap = m.packed(order, sizes, 1000, 0);
const wide = m.packed(order, sizes, 300, 0);
const isl = m.layout(order, sizes, 1000, 0, "clock").places;
const hidden = m.pieces({ start: ["a"], center: [], end: ["x"] }, { a: { start: 0, size: 32 } });
return {
  styles: m.styles,
  style: [m.style("float"), m.style("nope"), m.style(undefined), m.style("bare")],
  inset: m.styles.map(m.inset),
  curve: [m.curve("strip", 32), m.curve("float", 32), m.curve("island", 32), m.curve("capsule", 32), m.curve("bare", 32), m.curve("float", 40)],
  cap: cap.places, capOver: cap.overflow, capSpan: m.span(cap.places),
  wideOver: wide.overflow,
  pieces: m.pieces(order, isl),
  hidden: hidden,
  empty: m.span({})
};''')
ok("BarOrder.js has the looks: " + str(j.get("error", ""))[:200], "error" not in j)
if "error" not in j:
    ok("five looks, Strip first", j["styles"] == ["strip", "float", "island", "capsule", "bare"])
    ok("an unknown or missing look is Strip", j["style"] == ["float", "strip", "strip", "bare"])
    ok("Float, Island and Capsule stand 8 px off the edge; Strip and Bare on it", j["inset"] == [0, 8, 8, 8, 0])
    ok("the curve is two fifths of the bar's thickness, a capsule's half; square for Strip and Bare",
       j["curve"] == [0, 13, 13, 16, 0, 16])
    c = j["cap"]
    ok("Capsule packs the cells end to end, centred: 332 px of cells in 1000 start at 334",
       c["a"]["start"] == 334 and c["b"]["start"] == 366 and c["clock"]["start"] == 466 and c["c"]["start"] == 586 and c["d"]["start"] == 626 and j["capOver"] == 0)
    ok("Capsule's one piece runs from its first cell to its last", j["capSpan"] == {"from": 334, "to": 666})
    ok("cells that do not fit scroll as on any bar", j["wideOver"] == 32)
    p = j["pieces"]
    ok("Island: one piece per zone, as long as its cells", p["start"] == {"from": 0, "to": 132} and p["center"] == {"from": 440, "to": 560} and p["end"] == {"from": 920, "to": 1000})
    ok("a zone with no cell shown has no piece", j["hidden"] == {"start": {"from": 0, "to": 32}, "center": None, "end": None} and j["empty"] is None)

ui = rd("shell/services/Ui.qml")
ok("the look is the bar section's `style`, a choice shown at once, then let go once kept or refused",
   'readonly property string barStyle: BarOrder.style(barStyleWanted !== "" ? barStyleWanted : Layers.bar.style)' in ui
   and 'Layers.write("bar", u => Object.assign({}, u, { style: name }))' in ui
   and "onBarStyleKeptChanged: if (root.barStyleWanted === root.barStyleKept) root.barStyleWanted = \"\"" in ui
   and 'if (name === "bar")\n                root.barStyleWanted = "";' in ui)
ok("the system layer ships Strip", json.load(open(os.path.join(root, "shell/settings/bar.json"))).get("style") == "strip")
ok("what keeps clear of the bar reaches past its inset", "readonly property int barReach: barThickness + barInset" in ui
   and "Ui.barReach + 16" in rd("shell/bar/Osd.qml") and "DriveAsk.place(Ui.barEdge, Ui.barReach, 12)" in rd("shell/bar/DriveAsk.qml"))

bar = rd("shell/bar/Bar.qml")
ok("the window holds the inset and keeps windows clear of it",
   "implicitHeight: vertical ? 0 : thickness + inset" in bar and "implicitWidth: vertical ? thickness + inset : 0" in bar
   and "exclusiveZone: thickness + inset" in bar)
ok("the bar stands off the edge and the corners, never on the desktop's side",
   all(x in bar for x in ['anchors.topMargin: Ui.barEdge === "bottom" ? 0 : win.inset', 'anchors.bottomMargin: Ui.barEdge === "top" ? 0 : win.inset',
                          'anchors.leftMargin: Ui.barEdge === "right" ? 0 : win.inset', 'anchors.rightMargin: Ui.barEdge === "left" ? 0 : win.inset']))
ok("one surface for Strip and Float, curved only for Float; the hairline only on Strip",
   'color: win.look === "strip" || win.look === "float" ? Appearance.glassy(Theme.surface) : "transparent"' in bar
   and 'radius: win.look === "float" ? win.curve : 0' in bar and 'visible: win.look === "strip"' in bar)
ok("Island's pieces and Capsule's one are drawn behind the cells from the layout",
   'model: win.look === "island" ? BarOrder.zones : win.look === "capsule" ? ["all"] : []' in bar
   and bar.index('model: win.look === "island"') < bar.index("// ------------------------------------------- the cells (ADR 0282)")
   and "measure(next, at);" in bar and "measure(Ui.barOrder, at);" in bar
   and "BarOrder.packed(order, sizes, length, win.scroll)" in bar)
ok("a dragged bar still finds the screen's point with the bar off its edge",
   "+ bar.x;" in bar and "+ bar.y;" in bar)
ok("a middle click on the bar's empty part gives the next look, round; it never drags or closes a panel",
   "acceptedButtons: Qt.LeftButton | Qt.MiddleButton" in bar and "Ui.nextBarStyle();" in bar
   and "if (!pressed || !(pressedButtons & Qt.LeftButton)) return;" in bar and "if (m.button === Qt.MiddleButton) return;" in bar
   and "root.setBarStyle(all[(all.indexOf(root.barStyle) + 1) % all.length]);" in ui)
ok("a change of look lays the cells out again", "function onBarStyleChanged() { win.sliding = false; win.relayout(); }" in bar)
cells = bar[bar.index("id: launcherKind"):]
lab = len(re.findall(r"\b(Label|Text) \{", cells))
sty = len(re.findall(r"style: win\.textStyle", cells))
ico = len(re.findall(r"\b(Icon|SoundIcon|WifiIcon|BatteryIcon|SimurghMark) \{", cells))
sha = len(re.findall(r"shade: win\.shade", cells))
ok("on a bare bar every text in a cell is raised on the shade (%d of %d)" % (sty, lab), lab > 0 and sty == lab)
ok("and every icon in a cell has the shade under it (%d of %d)" % (sha, ico), ico > 0 and sha == ico)
ok("the Bluetooth cell, loaded later, takes the shade too",
   "item.shade = Qt.binding(() => win.shade);" in bar and "shade: root.shade" in rd("shell/bar/BluetoothCell.qml"))
for f in ["Icon", "WifiIcon", "BatteryIcon", "SoundIcon", "BluetoothIcon", "SimurghMark"]:
    s = rd("shell/components/%s.qml" % f)
    ok(f + ": the shade is the shape again one pixel lower, made only when asked for, with no effect",
       'property color shade: "transparent"' in s and "active: root.shade.a > 0" in s and "y: 1" in s and "z: -1" in s
       and not re.search(r"MultiEffect|ShaderEffect|DropShadow", s))
ok("no layer or effect in the bar for any look (ADR 0256)", not re.search(r"layer\.enabled|ShaderEffect|MultiEffect|DropShadow", bar))

view = rd("shell/launcher/bar/BarView.qml")
ok("the Bar page shows the five looks, chosen by a click, Left and Right or 1 to 5",
   'readonly property var names: ["strip", "float", "island", "capsule", "bare"]' in view
   and "onClicked: Ui.setBarStyle(tile.modelData)" in view and "looks.step(-1)" in view and "looks.step(1)" in view
   and "Ui.setBarStyle(names[event.key - Qt.Key_1])" in view and "activeFocusOnTab: true" in view)
ok("the looks come first on the page, above the picture of the screen (Saman, 2026-12-30)",
   view.index("id: looks") < view.index("// ---- The small screen") < view.index("// ---- The clock"))
ok("Ctrl+Tab and Ctrl+1 to 4 stay the menu's own: the looks take plain Tab and 1 to 5 only",
   "const plain = !(event.modifiers & Qt.ControlModifier);" in view and "if (plain && event.key === Qt.Key_Tab" in view
   and "!(event.modifiers & Qt.ControlModifier) && event.key >= Qt.Key_1 && event.key <= Qt.Key_5" in view)
ok("Tab from the picture reaches the looks; Down from them is the picture, Tab the clock's switches",
   "if (plain && event.key === Qt.Key_Tab && !looks.activeFocus && !dateRow.activeFocus && !hoursRow.activeFocus) {" in view
   and "dateRow.forceActiveFocus();" in view and "looks.forceActiveFocus();" in view)
ok("a bare bar's cells rest in the full text colour, so they read on the wallpaper",
   'hovered || keyed || Ui.barStyle === "bare" ? Theme.text : Theme.subtext' in rd("shell/components/BarCell.qml")
   and "square.used || win.shaded ? Theme.text : Theme.muted" in bar)
ok("one light on the pictures: the keys' or the pointer's, one soft fill, no ring",
   "color: tile.tileLit ? Theme.cursorFill : \"transparent\"" in view and "FocusRing" not in view[view.index("id: looks"):view.index("// ---- The small screen")])

# Review on #462: the pieces while cells slide, inside the bar; the middle
# click only on empty bar; writes waiting on the first read both kept; the
# open panel and the toasts keep clear of the bar's whole reach.
k = node("shell/services/BarOrder.js", ["settleRuns"], """
const was = { start: { from: 10, to: 60 }, center: null };
const next = { start: { from: 30, to: 120 }, center: { from: 200, to: 260 }, end: { from: 400, to: 520 } };
return ({ grow: m.settleRuns(was, next, 500), plain: m.settleRuns({}, next, 500),
      gone: m.settleRuns({}, { all: { from: -40, to: -2 } }, 500), clip: m.settleRuns({}, { all: { from: -12, to: 30 } }, 500) });
""")
ok("while cells slide, a piece spans where it was and where it goes", k["grow"]["start"] == {"from": 10, "to": 120})
ok("a piece is kept inside the bar's length (no paint in the inset)", k["plain"]["end"] == {"from": 400, "to": 500} and k["clip"]["all"] == {"from": 0, "to": 30})
ok("a piece with nothing inside the bar is none", k["gone"]["all"] is None)
ok("the pieces are measured with the slide's union and laid out again when it ends",
   "win.runs = BarOrder.settleRuns(win.sliding ? win.runs : {}, next, length);" in bar
   and re.search(r"win\.sliding = false;\s*\n\s*win\.relayout\(\);", bar) is not None)
ok("the middle click changes the look only where no cell is",
   "m.button === Qt.MiddleButton && !win.cellUnder(this, m.x, m.y)" in bar and "function cellUnder(from, x, y)" in bar)
layers = rd("shell/services/Layers.qml")
ok("writes made before the first read are kept one on top of the other",
   "const first = s.pending;" in layers and "return merge(a && typeof a === \"object\" && !Array.isArray(a) ? a : u);" in layers
   and "s.pending = merge;" not in layers)
ok("the open panel and the toasts keep clear of the bar's whole reach",
   "readonly property int barHeight: Ui.barReach" in rd("shell/panels/Panel.qml")
   and "readonly property int barHeight: Ui.barReach" in rd("shell/bar/Toasts.qml"))
acts = json.load(open(os.path.join(root, "system/usr/share/simurvan/actions.json")))
ids = {a["id"] for a in (acts if isinstance(acts, list) else acts.get("actions", []))}
ok("the menu finds each look", all("shell:bar" + s in ids for s in ["strip", "float", "island", "capsule", "bare"]))
menu = rd("shell/services/Menu.qml")
ok("and the menu's row sets it", all('name === "bar%s") Ui.setBarStyle("%s");' % (s, s) in menu for s in ["strip", "float", "island", "capsule", "bare"]))
sys.exit(1 if fails else 0)
PY
