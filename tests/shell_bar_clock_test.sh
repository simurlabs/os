#!/usr/bin/env bash
# The bar's clock (ADR 0353): its four formats (ClockFormat.js, run with
# node), the middle click's order, the choice kept in the user's layer of
# the bar section, a minute timer, the menu's two rows, and the clock held
# on the bar's exact middle whatever moves beside it (BarOrder.layout, run
# with node; and in a QML scene when PySide6 is there).
#
#   tests/shell_bar_clock_test.sh [REPO_ROOT]
set -uo pipefail
ROOT=$(cd "${1:-$(dirname "$0")/..}" && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, shutil, subprocess, sys, tempfile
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
    if not os.path.exists(src):
        return {"error": lib + " is missing"}
    prog = '''
const fs = require("fs");
const src = fs.readFileSync(process.argv[1], "utf8").replace(/^\\.pragma.*$/m, "");
const m = {}; new Function("exports", src + "\\n;''' + "".join("exports.%s = %s;" % (n, n) for n in names) + '''")(m);
const out = (function () { ''' + body + ''' })();
console.log(JSON.stringify(out));
'''
    r = subprocess.run(["node", "-e", prog, src], capture_output=True, text=True)
    try:
        return json.loads(r.stdout)
    except Exception:
        return {"error": (r.stderr or r.stdout)[-300:]}

# ---- the four formats
f = node("shell/services/ClockFormat.js", ["time", "date", "line", "next", "choice", "saved", "customFormat", "widest"], '''
const at = (h, mi) => new Date(2026, 11, 28, h, mi);
const C = (date, hours) => ({ date: date, hours: hours });
return {
  t24: m.line(at(14, 5), C(false, 24)), td24: m.line(at(14, 5), C(true, 24)),
  t12: m.line(at(14, 5), C(false, 12)), td12: m.line(at(14, 5), C(true, 12)),
  mid24: m.time(at(0, 0), C(false, 24)), mid12: m.time(at(0, 0), C(false, 12)),
  noon24: m.time(at(12, 0), C(false, 24)), noon12: m.time(at(12, 0), C(false, 12)),
  am1: m.time(at(0, 59), C(false, 12)), pm11: m.time(at(23, 59), C(false, 12)), am11: m.time(at(11, 59), C(false, 12)),
  nine: m.time(at(9, 7), C(false, 24)), nine12: m.time(at(9, 7), C(false, 12)),
  cyc: (function () { let c = C(true, 24); const s = []; for (let i = 0; i < 4; i++) { c = m.next(c); s.push(m.line(at(14, 5), c)); } return s; })(),
  dflt: m.choice(JSON.parse(require("fs").readFileSync(process.argv[1].replace(/services\\/ClockFormat.js$/, "settings/bar.json"), "utf8"))),
  none: m.choice({ date: "none", clock: "HH:mm" }), ap: m.choice({ clock: "h:mm AP" }),
  wins: m.choice({ date: "none", clock: "h:mm AP", clock_date: true, clock_hours: 24 }),
  jal: m.choice({ date: "jalali" }),
  keep: m.saved({ "//": "Your bar.", height: 40, clock: "HH:mm" }, C(false, 12)),
  custom: [m.customFormat({ clock: "hh:mm:ss" }), m.customFormat({ clock: "HH:mm" }), m.customFormat({ clock: "hh:mm:ss", clock_hours: 12 })],
  wide: [m.widest(C(true, 24)), m.widest(C(true, 12))]
};''')
ok("ClockFormat.js loads: " + str(f.get("error", ""))[:200], "error" not in f)
if "error" not in f:
    ok("time only, 24 hours: 14:05", f["t24"] == "14:05")
    ok("time and date, 24 hours: Mon 28 Dec 14:05", f["td24"] == "Mon 28 Dec 14:05")
    ok("time only, 12 hours: 2:05 PM", f["t12"] == "2:05 PM")
    ok("time and date, 12 hours: Mon 28 Dec 2:05 PM", f["td12"] == "Mon 28 Dec 2:05 PM")
    ok("midnight: 00:00 and 12:00 AM", f["mid24"] == "00:00" and f["mid12"] == "12:00 AM")
    ok("noon: 12:00 and 12:00 PM", f["noon24"] == "12:00" and f["noon12"] == "12:00 PM")
    ok("the edges of AM and PM: 12:59 AM, 11:59 AM, 11:59 PM", f["am1"] == "12:59 AM" and f["am11"] == "11:59 AM" and f["pm11"] == "11:59 PM")
    ok("24 hours pads the hour (09:07), 12 hours does not (9:07 AM)", f["nine"] == "09:07" and f["nine12"] == "9:07 AM")
    ok("a middle click changes one thing at a time and four come back: " + " | ".join(f["cyc"]),
       f["cyc"] == ["14:05", "2:05 PM", "Mon 28 Dec 2:05 PM", "Mon 28 Dec 14:05"])
    ok("the default is unchanged: the date and 24 hours", f["dflt"] == {"date": True, "hours": 24})
    ok("the older keys still speak: date none hides the date, an AP format is 12 hours",
       f["none"] == {"date": False, "hours": 24} and f["ap"] == {"date": True, "hours": 12})
    ok("the new keys win over the older ones", f["wins"] == {"date": True, "hours": 24})
    ok("the Persian date counts as a date shown", f["jal"]["date"] is True)
    ok("the choice is written into the user's layer, every other key kept",
       f["keep"] == {"//": "Your bar.", "height": 40, "clock": "HH:mm", "clock_date": False, "clock_hours": 12})
    ok("a hand-written clock format keeps working until a choice is made",
       f["custom"] == ["hh:mm:ss", "", ""])
    ok("the time's room is its widest form, so it never jitters", f["wide"] == [["00:00"], ["00:00 AM", "00:00 PM"]])

# ---- clicks made before the first read all count (review on #413)
q = node("shell/services/ClockFormat.js", ["current", "next", "choice"], '''
const layers = m.choice({});
let wanted = null;
for (let i = 0; i < 2; i++) wanted = m.next(m.current(wanted, layers));
const two = m.current(wanted, layers);
let w2 = null;
w2 = { date: !m.current(w2, layers).date, hours: m.current(w2, layers).hours };
w2 = { date: m.current(w2, layers).date, hours: m.current(w2, layers).hours === 24 ? 12 : 24 };
return { two: two, both: m.current(w2, layers), none: m.current(null, layers) };''')
ok("ClockFormat.current loads: " + str(q.get("error", ""))[:200], "error" not in q)
if "error" not in q:
    ok("two middle clicks while the file is still read advance twice", q["two"] == {"date": False, "hours": 12})
    ok("both switches flipped before the read both count", q["both"] == {"date": False, "hours": 12})
    ok("with nothing waiting the layers' choice shows", q["none"] == {"date": True, "hours": 24})
st = node("shell/services/ClockFormat.js", ["settle"], '''
const w = { date: false, hours: 12 };
return [m.settle(w, { date: true, hours: 24 }), m.settle(w, { date: false, hours: 12 }), m.settle(null, { date: true, hours: 24 })];''')
ok("a layer change that does not carry the waiting choice (another layer loading) keeps it; the layers showing it let it go: " + str(st)[:120],
   st == [{"date": False, "hours": 12}, None, None])
clk = rd("shell/services/Clock.qml")
ok("Clock shows the choice waiting to be written, and lets it go once the layers show it or the write is refused",
   "property var wanted: null" in clk and "ClockFormat.current(root.wanted, root.fromLayers)" in clk
   and "onFromLayersChanged: root.wanted = ClockFormat.settle(root.wanted, root.fromLayers)" in clk and "function onRefused(" in clk)
ok("Layers says when a waiting write was refused", "signal refused(string name)" in rd("shell/services/Layers.qml")
   and "root.refused(s.name)" in rd("shell/services/Layers.qml"))

# ---- the user's layer is written only once it was read (review on #413)
w = node("shell/services/LayerWrite.js", ["parse", "afterFail", "decide"], '''
const NF = 2;
return {
  ok: m.parse('{"height": 40}'), arr: m.parse("[1]"), bad: m.parse("{nope"), empty: m.parse(""),
  missing: m.afterFail(NF, NF), perm: m.afterFail(3, NF), notfile: m.afterFail(4, NF), unknown: m.afterFail(1, NF),
  d: ["loading", "ready", "missing", "broken", "unreadable", "anything"].map(m.decide)
};''')
ok("LayerWrite.js loads: " + str(w.get("error", ""))[:200], "error" not in w)
if "error" not in w:
    ok("a JSON object read is ready with its keys", w["ok"] == {"state": "ready", "data": {"height": 40}})
    ok("a file that is not a JSON object is broken, with no keys", w["arr"]["state"] == "broken" and w["bad"]["state"] == "broken"
       and w["empty"]["state"] == "broken" and w["bad"]["data"] == {})
    ok("only a file that is not there counts as an empty layer; a denied or odd read is unreadable",
       w["missing"] == "missing" and w["perm"] == "unreadable" and w["notfile"] == "unreadable" and w["unknown"] == "unreadable")
    ok("a write waits while the first read runs, goes ahead once read or missing, never over a broken or unreadable file",
       w["d"] == ["wait", "write", "write", "refuse", "refuse", "refuse"])

# ---- the clock on the bar's exact middle
lay = node("shell/services/BarOrder.js", ["layout", "move", "defaults"], '''
const L = 1366;
const base = { launcher: 40, workspaces: 180, window: 240, clock: 150, sound: 40, wifi: 40, battery: 40, media: 160, tray: 90 };
const sizes = Object.assign({}, base);
const order = { start: ["launcher", "workspaces", "window"], center: ["clock"], end: ["media", "tray", "sound", "wifi", "battery"] };
const mid = (r) => r.places.clock.start + r.places.clock.size / 2;
const at = (o, s, len) => m.layout(o, s, len || L, 0, "clock");
const out = {};
out.rest = mid(at(order, sizes));
// A wide neighbour dropped next to the clock, before it and after it.
out.before = mid(at(m.move(order, "media", "center", "clock"), sizes));
out.beforeRoom = mid(at(m.move(order, "media", "center", "clock"), Object.assign({}, sizes, { window: 200 })));
const after = at(m.move(order, "media", "center", ""), sizes);
out.after = mid(after);
out.afterMedia = after.places.media.start - (after.places.clock.start + after.places.clock.size);
const bef = at(m.move(order, "media", "center", "clock"), sizes);
out.beforeMedia = bef.places.clock.start - (bef.places.media.start + bef.places.media.size);
// While a cell is carried (the trial order), and with a wider start zone.
out.carried = mid(at(m.move(order, "sound", "center", "clock"), Object.assign({}, sizes, { window: 300 })));
// The clock wider (the date shown, 12 hours) or narrower (time only).
out.wider = mid(at(order, Object.assign({}, sizes, { clock: 197 })));
out.narrow = mid(at(order, Object.assign({}, sizes, { clock: 61 })));
// A start zone too long for its half: nothing overlaps the clock.
const crowd = at(order, Object.assign({}, sizes, { window: 520 }));
out.crowdGap = crowd.places.clock.start - (crowd.places.window.start + crowd.places.window.size);
// Without a pin the centre zone is centred as one block, as before.
out.unpinned = m.layout(order, sizes, L, 0).places.clock.start;
// The clock moved to the start: no pin applies there.
const moved = m.move(order, "clock", "start", "");
out.moved = at(moved, sizes).places.clock.start === 40 + 180 + 240;
return out;''')
ok("BarOrder.layout loads: " + str(lay.get("error", ""))[:200], "error" not in lay)
if "error" not in lay:
    C = 1366 / 2
    ok("at rest the clock's middle is the bar's middle (683): %s" % lay["rest"], abs(lay["rest"] - C) <= 0.5)
    ok("a wide icon dropped before the clock does not move it: %s" % lay["beforeRoom"], abs(lay["beforeRoom"] - C) <= 0.5)
    ok("only a side with no room left in its half slides the centre, by as little as it must (12 px here): %s" % lay["before"],
       lay["before"] == C + 12)
    ok("a wide icon dropped after the clock does not move it: %s" % lay["after"], abs(lay["after"] - C) <= 0.5)
    ok("the icon beside it meets it with no gap and no overlap", lay["afterMedia"] == 0 and lay["beforeMedia"] == 0)
    ok("while an icon is carried next to it the clock stays: %s" % lay["carried"], abs(lay["carried"] - C) <= 0.5)
    ok("a wider or narrower clock (another format) keeps its middle: %s %s" % (lay["wider"], lay["narrow"]),
       abs(lay["wider"] - C) <= 0.5 and abs(lay["narrow"] - C) <= 0.5)
    ok("a start zone too long for its half never overlaps the clock (gap %s)" % lay["crowdGap"], lay["crowdGap"] >= 0)
    ok("without the pin the old centring is unchanged", lay["unpinned"] == round((1366 - 150) / 2))
    ok("a clock moved to the start sits at the start's end", lay["moved"] is True)

# ---- wiring in the shell
bar = rd("shell/bar/Bar.qml")
clock = rd("shell/services/Clock.qml")
layers = rd("shell/services/Layers.qml")
view = rd("shell/launcher/bar/BarView.qml")
ok("the bar lays its cells out with the clock pinned to the middle",
   re.search(r"BarOrder\.layout\([^)]*\"clock\"\)", bar) is not None)
ok("a middle click on the clock moves to the next format", "onMiddleClicked: Clock.cycle()" in bar)
ok("the clock's time is ClockFormat's, its room the widest time (tabular digits)",
   "Clock.time" in bar and "TextMetrics" in bar and "Clock.widest" in bar and '"tnum": 1' in bar)
ok("Clock.qml uses ClockFormat.js and a minute timer, never seconds",
   'import "ClockFormat.js" as ClockFormat' in clock and "precision: SystemClock.Minutes" in clock
   and "SystemClock.Seconds" not in clock and "interval: 1000" not in clock)
ok("Clock.qml keeps the choice through the layers, written to the user's layer",
   "function cycle()" in clock and "function setChoice(" in clock and "Layers.write(\"bar\"" in clock)
ok("Layers writes a user layer atomically, and never over a file it could not read",
   "atomicWrites: true" in layers and "function write(" in layers and 'import "LayerWrite.js" as LayerWrite' in layers
   and "LayerWrite.decide(" in layers)
ok("Layers knows a missing file from an unreadable one (FileViewError.FileNotFound), and flushes a waiting write after the read",
   "FileViewError.FileNotFound" in layers and "LayerWrite.afterFail(" in layers and 'property string readState: "loading"' in layers
   and layers.count("root.flush()") >= 2)
ok("the write merges into what was read, at write time (a function of the user's layer)",
   "s.pending(s.user.data)" in layers and 'Layers.write("bar", u => ClockFormat.saved(u, ' in clock)
ok("no detached mkdir races the write: FileView makes the folder itself, and a failed save is said",
   "execDetached" not in layers and "onSaveFailed" in layers)
ok("the menu's Bar page has the two switches, flipped by Enter, Space or a click, no side arrows",
   'title: "Show the date"' in view and 'title: "24-hour clock"' in view
   and "component ToggleRow: PanelRow" in view and "steps: true" not in view)
ok("Up from the first switch goes to the bar's looks, and Up from there gives the keys back to the picture: the row lets go of focus first (ADR 0377)",
   "looks.forceActiveFocus();" in view
   and re.search(r"looks\.focus = false;\s*\n\s*root\.forceActiveFocus\(\)", view) is not None)
ok("the switches read and write Clock's choice",
   "Clock.choice.date" in view and "Clock.choice.hours === 24" in view and "Clock.setChoice(" in view)
ok("no radius number in the clock's QML", not re.search(r"radius:\s*\d", view) and not re.search(r"radius:\s*\d", clock))
ok("no KeyHints on the Bar page", "KeyHints" not in view)
ok("the shipped bar section documents the new keys", "clock_date" in rd("shell/settings/bar.json") or "clock_date" in rd("docs/CONFIG.md"))
ok("ADR 0353 is written and indexed", any(n.startswith("0353-") for n in os.listdir(os.path.join(root, "docs/adr")))
   and "0353-" in rd("docs/adr/README.md"))

# ---- the same layout in a QML scene (offscreen), when PySide6 is here
try:
    from PySide6 import QtGui, QtQml  # noqa: F401
    have = True
except Exception:
    have = False
if not have:
    print("SKIP the QML scene: no PySide6 with QtGui here (the node checks above run the same function)")
else:
    d = tempfile.mkdtemp()
    shutil.copy(os.path.join(root, "shell/services/BarOrder.js"), d)
    open(os.path.join(d, "t.qml"), "w").write('''
import QtQuick
import "BarOrder.js" as BarOrder
Item {
    id: bar; width: 1366; height: 32
    property var sizes: ({ launcher: 40, workspaces: 180, clock: 150, media: 160, sound: 40 })
    property var order: ({ start: ["launcher", "workspaces"], center: ["clock"], end: ["media", "sound"] })
    property var at: BarOrder.layout(order, sizes, width, 0, "clock").places
    Rectangle { id: clock; x: bar.at.clock.start; width: bar.at.clock.size; height: 32 }
    function centre() { return clock.x + clock.width / 2; }
    function widerNeighbour() { order = BarOrder.move(order, "media", "center", "clock"); }
}''')
    py = '''
import sys
from PySide6.QtCore import QUrl
from PySide6.QtGui import QGuiApplication
from PySide6.QtQml import QQmlComponent, QQmlEngine
app = QGuiApplication(sys.argv)
e = QQmlEngine(); c = QQmlComponent(e, QUrl.fromLocalFile(sys.argv[1]))
o = c.create()
if o is None:
    print("ERR", c.errorString()); sys.exit(1)
a = o.property("width") / 2
from PySide6.QtCore import QMetaObject, Q_RETURN_ARG, Q_ARG
def centre():
    return QMetaObject.invokeMethod(o, "centre", Q_RETURN_ARG("QVariant"))
r1 = centre(); QMetaObject.invokeMethod(o, "widerNeighbour"); r2 = centre()
print(a, r1, r2)
'''
    r = subprocess.run([sys.executable, "-c", py, os.path.join(d, "t.qml")], capture_output=True, text=True,
                       env=dict(os.environ, QT_QPA_PLATFORM="offscreen"), timeout=60)
    nums = r.stdout.split()
    try:
        a, r1, r2 = (float(x) for x in nums[-3:])
        ok("in a QML scene the clock's centre is the bar's, before and after a wider neighbour: %s %s %s" % (a, r1, r2),
           abs(r1 - a) <= 0.5 and abs(r2 - a) <= 0.5)
    except Exception:
        ok("the QML scene runs: " + (r.stdout + r.stderr)[-300:], False)
    shutil.rmtree(d, ignore_errors=True)
sys.exit(1 if fails else 0)
PY
