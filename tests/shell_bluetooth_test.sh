#!/usr/bin/env bash
# The Bluetooth panel (ADR 0199), read from the files themselves:
#  - connected devices first, each with its battery as a clear bar when
#    it has one, then paired, then nearby;
#  - one row per device: its kind, its name, one quiet word;
#  - Enter connects or disconnects (pairs a new one first), T trusts,
#    Delete forgets, S looks for devices, V makes this computer visible;
#  - the keyboard follows a device when it moves between groups.
# ADR 0212 (changed expectations marked): connected devices are cards, two
# to a row, with the battery as ten cells; one line under the answer says a
# battery running out or where the sound plays; opening looks for devices
# for 30 seconds; devices that only show an address are counted; a device
# paired here connects right after.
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
btjs = rd("shell/services/Bt.js")

ok("connected, paired and nearby are their own groups",
   "devices.filter(d => d.connected)" in page and "d.paired && !d.connected" in page and "!d.paired && !d.connected" in page)
ok("connected devices come first", page.find("root.connected : []") < page.find("root.paired : []") < page.find("root.found : []"))
# changed (ADR 0212): the battery is ten cells on a card, not a 6 px bar
ok("a connected device's battery is ten cells and the percent", "visible: card.battery" in page and "model: 10" in page and "Bt.cells(card.device.battery, 10)" in page and "Bt.percent(card.device.battery)" in page)
ok("a low battery is a warning", "card.lowBattery ? Theme.warning" in page and "Bt.low(device.battery)" in page)
ok("a device shows its kind", "Bt.kindOf(" in page and all(k in btjs for k in ['"headphones"', '"speaker"', '"mouse"', '"keyboard"', '"phone"']))
ok("there is a phone icon", '"phone":' in icons)
ok("Enter connects, disconnects or pairs", "Qt.Key_Return" in page and "d.disconnect()" in page and "d.pair()" in page and "d.connect()" in page)
ok("T trusts a paired device", "Qt.Key_T && device.paired" in page and "device.trusted = !device.trusted" in page)
ok("Delete forgets a paired device", "Qt.Key_Delete" in page and "device.forget()" in page)
ok("S looks for devices, or stops", "Qt.Key_S" in page and "root.stopLooking(); else root.look()" in page)
ok("V makes this computer visible", "Qt.Key_V" in page and "adapter.discoverable = !adapter.discoverable" in page)
# changed (ADR 0212): hidden is the quiet default and goes unsaid
ok("this computer's name shows when visible", "Others can find" in page and "root.adapter.discoverable" in page)
ok("ADR 0212: connected devices are cards, two to a row", "component DeviceCard" in page and "columns: 2" in page and "model: root.on ? root.connected : []" in page)
ok("ADR 0212: an odd last card takes the whole row", "root.connected.length % 2 === 1 ? 2 : 1" in page)
ok("ADR 0212: one line under the answer from Bt.note", "Bt.note(" in page and "root.summaryNote.text" in page and "summaryNote.warn" in page)
ok("ADR 0212: where the sound plays comes from PipeWire", "Pipewire.defaultAudioSink" in page and "PwObjectTracker" in page and "Bt.isSound(" in page and '"♪ Sound"' in page)
ok("ADR 0212: opening looks for 30 seconds, counting down", "Component.onCompleted: root.look()" in page and "lookSpan: 30000" in page and '"Looking · " + root.lookLeft + " s"' in page)
ok("ADR 0212: looking stops when its time is up", "if (root.lookLeft === 0) root.stopLooking()" in page)
ok("ADR 0212: devices showing only an address are counted, not listed", "Bt.named(d.name, d.deviceName)" in page and "Bt.unnamedNote(root.unnamed)" in page)
ok("ADR 0212: a device paired here connects right after", "root.pairing = d.address" in page and "root.pairing === modelData.address" in page and "modelData.connect()" in page)
ok("ADR 0212: Left and Right walk between cards", "next.device.connected" in page)
ok("ADR 0212: paired devices are headed Saved", 'text: "Saved"' in page)
ok("not trusted is said", "Not trusted" in page)
ok("the keyboard follows a device between groups", "root.chosen = device.address" in page and "function refind()" in page and "onActiveFocusItemChanged" in page)
ok("looking stops when the panel closes", "Component.onDestruction: if (adapter && adapter.discovering) adapter.discovering = false" in page)
ok("key hints name every key", all(k in page for k in ['"Trust"', '["Del", "Forget"]', '"Look"', '"Show"']))

print(f"shell bluetooth: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
