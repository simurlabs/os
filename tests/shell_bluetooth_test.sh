#!/usr/bin/env bash
# The Bluetooth panel (ADR 0199), read from the files themselves:
#  - connected devices first, each with its battery as a clear bar when
#    it has one, then paired, then nearby;
#  - one row per device: its kind, its name, one quiet word;
#  - Enter connects or disconnects (pairs a new one first), T trusts,
#    Delete forgets, S looks for devices, V makes this computer visible;
#  - the keyboard follows a device when it moves between groups.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import os, sys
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
icons = rd("shell/components/Icons.js")

ok("connected, paired and nearby are their own groups",
   "devices.filter(d => d.connected)" in page and "d.paired && !d.connected" in page and "!d.paired && !d.connected" in page)
ok("connected devices come first", page.find("root.connected : []") < page.find("root.paired : []") < page.find("root.found : []"))
ok("a device's battery is a clear 6 px bar", "visible: row.battery" in page and "height: 6" in page and "device.battery" in page)
ok("a low battery is a warning", "battery <= 0.2 ? Theme.warning" in page)
ok("a device shows its kind", all(k in page for k in ['"headphones"', '"speaker"', '"mouse"', '"keyboard"', '"phone"']))
ok("there is a phone icon", '"phone":' in icons)
ok("Enter connects, disconnects or pairs", "Qt.Key_Return" in page and "d.disconnect()" in page and "d.pair()" in page and "d.connect()" in page)
ok("T trusts a paired device", "Qt.Key_T && device.paired" in page and "device.trusted = !device.trusted" in page)
ok("Delete forgets a paired device", "Qt.Key_Delete" in page and "device.forget()" in page)
ok("S looks for devices", "Qt.Key_S" in page and "adapter.discovering = !adapter.discovering" in page)
ok("V makes this computer visible", "Qt.Key_V" in page and "adapter.discoverable = !adapter.discoverable" in page)
ok("this computer's name shows when visible", "Visible as" in page and "Not visible to others" in page)
ok("not trusted is said", "Not trusted" in page)
ok("the keyboard follows a device between groups", "root.chosen = device.address" in page and "function refind()" in page and "onActiveFocusItemChanged" in page)
ok("looking stops when the panel closes", "Component.onDestruction: if (adapter && adapter.discovering) adapter.discovering = false" in page)
ok("key hints name every key", all(k in page for k in ['["T", "Trust"]', '["Del", "Forget"]', '["S", "Look"]', '["V", "Visible"]']))

print(f"shell bluetooth: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
