#!/usr/bin/env bash
# ADR 0349: the Bluetooth panel searches on its own while it is open.
#  - Nearby rows are an icon and a name; a click connects (pairs first);
#  - while it searches, one plain "Searching…" line; no hints, no count of
#    unnamed devices, no note beside the heading;
#  - opening the page starts the search through the BtSearch service and
#    closing it stops it; a search BlueZ ends on its own is started again;
#    the adapter turning on while open starts it; holding twice is one
#    search; pairing and a pairing question pause it.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, re, sys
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

page = rd("shell/panels/pages/BluetoothPage.qml")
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
   "if (!root.adapter.discovering)" in svc and "root.ours = true" in svc and "if (root.ours" in svc)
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

print(f"shell bt search: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
