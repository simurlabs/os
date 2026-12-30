#!/usr/bin/env bash
# simurvan:lane host arch
# ADR 0349: the Bluetooth panel searches on its own while it is open.
#  - Nearby rows are an icon and a name; a click connects (pairs first);
#  - while it searches, one plain "Searching…" line; no hints, no count of
#    unnamed devices, no note beside the heading;
#  - opening the page starts the search through the BtSearch service and
#    closing it stops it; a search BlueZ ends on its own is started again;
#    the adapter turning on while open starts it; holding twice is one
#    search; pairing and a pairing question pause it.
#  - run: the service itself, under Qt's qml runtime, against a fake
#    adapter: holding twice starts one search and closing stops it; a
#    search already running is left alone; a start BlueZ refuses is tried
#    again; closing while it waits (the adapter off) never leaves it
#    resting for the next opening; a search BlueZ ends is started again; a
#    start still on its way when the page closes is stopped when it lands;
#    a start BlueZ refused never makes another program's later search ours
#    (an ask is forgotten after askLimit); a new default adapter is searched
#    on and the old one's search, ours, is stopped (skipped where Qt has no runtime; CI's Quickshell job has one).
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
QML=
for q in ${BT_SEARCH_QML:-} /usr/lib/qt6/bin/qml /usr/bin/qml6; do
    [[ -x $q ]] && { QML=$q; break; }
done
python3 - "$ROOT" "$QML" <<'PY'
import os, re, subprocess, sys, tempfile
root, qml = sys.argv[1], sys.argv[2]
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

page = rd("shell/panels/bluetooth/BluetoothPage.qml")
svc = rd("shell/services/BtSearch.qml")
rows = page.split("component DeviceRow")[1] if "component DeviceRow" in page else ""

# The Nearby section, clean.
ok("nearby: no hint to put a device in pairing mode", "Put the device in pairing mode" not in page)
ok("nearby: no hint to press S", "Press S to look" not in page)
ok("nearby: no count of devices without a name", "Bt.unnamedNote(" not in page and "root.unnamed" not in page)
ok("nearby: no note beside the heading", '"Looking…"' not in page and re.search(r'text: "Nearby"\s*\n\s*note:', page) is None)
ok("nearby: one plain Searching… line while it searches", page.count('"Searching…"') == 1 and "BtSearch.searching" in page)
ok("nearby: rows are icon and name only: a nearby row wears no word of its own",
   "plain: true" in page and "property bool plain" in rows and "row.plain && !row.busy" in rows)
ok("nearby: a click still connects or pairs", "onClicked: { k.forceActiveFocus(); root.activate(k.device); }" in page)

# The search, at the root: a service the page holds while it is open.
ok("BtSearch is a singleton service", "pragma Singleton" in svc and "Singleton {" in svc and "Quickshell.Bluetooth" in svc)
ok("the page holds the search when it opens and lets go when it closes",
   "BtSearch.hold(root)" in page and "BtSearch.release(root)" in page and "Component.onDestruction" in page)
ok("the page no longer drives the adapter itself", "adapter.discovering = true" not in page and "adapter.discovering = false" not in page and "lookSpan" not in page and "id: lookTimer" not in page)
ok("holding is idempotent: one holder counted once", "indexOf(owner) < 0" in svc and "root.holders.filter(" in svc)
ok("it searches only while held, the adapter on and nothing pairing",
   re.search(r"readonly property bool wanted: root\.holders\.length > 0 && root\.adapter !== null && root\.adapter\.enabled && BtAgent\.question === null && !root\.pairing", svc) is not None)
ok("it starts only when not already searching, and stops only a search it started",
   "if (!root.adapter.discovering)" in svc and "root.ours = true" in svc and "(root.ours || root.asked)" in svc)
ok("a search is ours only once the adapter says it is looking",
   "if (root.asked) {" in svc and svc.index("root.asked = true") < svc.index("root.adapter.discovering = true"))
ok("a new default adapter is handled: its own search, the old one's stopped",
   "onAdapterChanged:" in svc and "root.searchedOn" in svc)
ok("the adapter turning on while open starts it", "function onEnabledChanged()" in svc and "onWantedChanged: root.apply()" in svc)
ok("a search BlueZ ends on its own is started again after a pause, waiting longer each time",
   "function onDiscoveringChanged()" in svc and "retry.restart()" in svc and "Math.min(root.wait * 2" in svc)
ok("a search is never left running forever: it rests after a long while",
   "id: rest" in svc and "interval: root.restAfter" in svc)
ok("pairing pauses it, and a pairing stuck in silence does not hold it forever",
   "property bool pairing" in svc and "id: pairingCap" in svc and "BtSearch.pairing = true" in page)
ok("the page says searching from the adapter, as the bar does", "readonly property bool searching: root.adapter !== null && root.adapter.discovering" in svc)

# The record.
ok("ADR 0349: the record is written and indexed",
   os.path.exists(os.path.join(root, "docs/adr/0349-bluetooth-searches-on-open.md"))
   and "0349-bluetooth-searches-on-open.md" in rd("docs/adr/README.md"))

# The service run, against a fake adapter. Writes to the adapter go through
# ask(), so a start BlueZ refuses can leave `discovering` untouched, as the
# real adapter does; times are shortened.
FAKE = """import QtQuick
QtObject {
    property bool enabled: true
    property bool discovering: false
    property string mode: "accept"   // accept | reject | late
    property int starts: 0
    property int stops: 0
    property var pending: null
    function ask(v) {
        if (v) starts++; else stops++;
        if (mode === "accept" || !v) discovering = v;
        else if (mode === "late") pending = v;
    }
    function land() { if (pending !== null) { discovering = pending; pending = null; } }
}
"""
SCENARIOS = {
    "holding twice is one search, and closing stops it": """
        [0, () => { s.hold(a); s.hold(a); }],
        [50, () => check(ad.starts === 1 && ad.discovering, "one start")],
        [0, () => { s.release(a); }],
        [50, () => check(ad.stops === 1 && !ad.discovering, "stopped on close")],
        [0, () => { s.release(a); }],
        [50, () => check(ad.stops === 1, "letting go twice stops once")],""",
    "a search already running is left alone": """
        [0, () => { ad.discovering = true; s.hold(a); }],
        [50, () => check(ad.starts === 0, "no second start")],
        [0, () => { s.release(a); }],
        [50, () => check(ad.stops === 0 && ad.discovering, "not stopped")],""",
    "a start BlueZ refuses is tried again": """
        [0, () => { ad.mode = "reject"; s.hold(a); }],
        [10, () => check(ad.starts === 1 && !s.ours, "asked once, not ours")],
        [300, () => check(ad.starts >= 2, "asked again: " + ad.starts)],
        [0, () => { ad.mode = "accept"; }],
        [600, () => check(ad.discovering, "searching once BlueZ takes it")],
        [0, () => { var n = ad.starts; s.release(a); }],
        [50, () => check(!ad.discovering, "stopped on close")],""",
    "closing while the adapter is off does not leave the next opening resting": """
        [0, () => { s.hold(a); }],
        [50, () => { ad.enabled = false; ad.discovering = false; }],
        [50, () => { s.release(a); }],
        [1700, () => { ad.enabled = true; s.hold(a); }],
        [100, () => check(ad.discovering && !s.rested, "searching on reopening")],""",
    "a search BlueZ ends is started again": """
        [0, () => { s.hold(a); }],
        [50, () => { ad.discovering = false; }],
        [200, () => check(ad.starts === 2 && ad.discovering, "started again: " + ad.starts)],""",
    "a start on its way when the page closes is stopped when it lands": """
        [0, () => { ad.mode = "late"; s.hold(a); }],
        [30, () => { s.release(a); }],
        [30, () => { ad.land(); }],
        [100, () => check(!ad.discovering, "stopped when it landed")],""",
    "a refused start never claims another program's later search": """
        [0, () => { ad.mode = "reject"; s.hold(a); }],
        [10, () => { s.release(a); }],
        [400, () => { ad.discovering = true; }],
        [100, () => check(ad.discovering && ad.stops === 0 && !s.ours, "other program's search left alone")],""",
    "a new default adapter is searched on, and ours on the old one stopped": """
        [0, () => { s.hold(a); }],
        [50, () => check(ad.discovering, "old adapter searching")],
        [0, () => { s.adapter = ad2; }],
        [100, () => check(ad2.starts === 1 && ad2.discovering && !ad.discovering, "new adapter searching, old stopped")],
        [0, () => { s.release(a); }],
        [50, () => check(!ad2.discovering, "stopped on close")],""",
}
ok("the run can shorten the service's times: they are named",
   all(re.search(r"readonly property int %s: \d+" % n, svc) for n in ("restAfter", "firstWait", "maxWait", "pairingLimit", "askLimit")))
def service_under_test(svc):
    t = svc.replace("pragma Singleton\n", "")
    t = t.replace("import Quickshell.Bluetooth\n", "").replace("import Quickshell\n", "")
    t = t.replace("Singleton {", "Item {\n    property var question: null", 1)
    t = t.replace("BtAgent.question", "root.question")
    t = t.replace("readonly property var adapter: Bluetooth.defaultAdapter", "property var adapter: null")
    t = re.sub(r"root\.adapter\.discovering = (true|false)", r"root.adapter.ask(\1)", t)
    t = re.sub(r"(readonly property int restAfter:) \d+", r"\1 1500", t)
    t = re.sub(r"(readonly property int firstWait:) \d+", r"\1 40", t)
    t = re.sub(r"(readonly property int maxWait:) \d+", r"\1 160", t)
    t = re.sub(r"(readonly property int pairingLimit:) \d+", r"\1 1000", t)
    t = re.sub(r"(readonly property int askLimit:) \d+", r"\1 300", t)
    return t
if not qml:
    print("skip: no Qt qml runtime for the run")
elif svc:
    for name, steps in SCENARIOS.items():
        with tempfile.TemporaryDirectory() as d:
            open(os.path.join(d, "Svc.qml"), "w").write(service_under_test(svc))
            open(os.path.join(d, "Fake.qml"), "w").write(FAKE)
            open(os.path.join(d, "run.qml"), "w").write("""import QtQuick
Item {
    id: a
    Fake { id: ad }
    Fake { id: ad2 }
    Svc { id: s; adapter: ad }
    property var bad: []
    function check(c, what) { if (!c) bad.push(what); }
    property var steps: [%s
        [0, () => {}]]
    property int i: 0
    Timer {
        id: t; interval: 0; running: true
        onTriggered: {
            a.steps[a.i][1]();
            a.i++;
            if (a.i < a.steps.length) { t.interval = a.steps[a.i][0]; t.start(); }
            else { console.log("bt-run " + (a.bad.length ? a.bad.join("; ") : "OK")); Qt.quit(); }
        }
    }
}
""" % steps)
            env = dict(os.environ, QT_QPA_PLATFORM="offscreen", QT_FORCE_STDERR_LOGGING="1")
            try:
                out = subprocess.run([qml, os.path.join(d, "run.qml")], capture_output=True, text=True, timeout=30, env=env)
                text = out.stdout + out.stderr
            except Exception as e:
                text = str(e)
            m = re.search(r"bt-run (.*)", text)
            ok("run: " + name + ("" if m and m.group(1) == "OK" else " (" + (m.group(1) if m else text.strip()[-300:]) + ")"),
               m is not None and m.group(1) == "OK")

print(f"shell bt search: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
