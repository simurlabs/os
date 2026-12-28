#!/usr/bin/env bash
# The Bluetooth panel (ADR 0199), read from the files themselves:
#  - connected devices first, each with its battery as a clear bar when
#    it has one, then paired, then nearby;
#  - one row per device: its kind, its name, one quiet word;
#  - Enter connects or disconnects (pairs a new one first), T trusts,
#    Delete forgets, V makes this computer visible (ADR 0349: no S; the
#    panel searches on its own while open);
#  - the keyboard follows a device when it moves between groups.
# ADR 0212 (changed expectations marked): connected devices are cards, two
# to a row, with the battery as ten cells; one line under the answer says a
# battery running out or where the sound plays; opening looks for devices
# for 30 seconds; devices that only show an address are counted; a device
# paired here connects right after.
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

page = rd("shell/panels/bluetooth/BluetoothPage.qml")
icons = rd("shell/components/Icons.js")
btjs = rd("shell/services/Bt.js")

ok("connected, paired and nearby are their own groups",
   "devices.filter(d => d.connected)" in page and "d.paired && !d.connected" in page and "!d.paired && !d.connected" in page)
ok("connected devices come first", page.find("root.connected : []") < page.find("root.paired : []") < page.find("root.found : []"))
# changed (ADR 0212): the battery is ten cells on a card, not a 6 px bar
# changed (ADR 0290): the battery is a ring round the icon, and the percent large.
ok("ADR 0290: a connected device's battery is a ring and the percent", "id: ring" in page and "Bt.percent(card.device.battery) / 100" in page and "Math.PI * 2 * share" in page and "visible: card.battery" in page and "20 * Appearance.textScale" in page)
ok("a low battery is a warning", "card.lowBattery ? Theme.warning" in page and "Bt.low(device.battery)" in page)
ok("a device shows its kind", "Bt.kindOf(" in page and all(k in btjs for k in ['"headphones"', '"speaker"', '"mouse"', '"keyboard"', '"phone"']))
icons_js = rd("shell/components/Icons.js")
mouse = re.search(r'"mouse": "([^"]+)"', icons_js)
phone = re.search(r'"phone": "([^"]+)"', icons_js)
ok("ADR 0276: a mouse is drawn with its buttons, never as a phone", mouse is not None and phone is not None and mouse.group(1) != phone.group(1) and "M12 3V10" in mouse.group(1) and "M6 10H18" in mouse.group(1))
ok("there is a phone icon", '"phone":' in icons)
ok("Enter connects, disconnects or pairs", "Qt.Key_Return" in page and "d.disconnect()" in page and "d.pair()" in page and "d.connect()" in page)
ok("T trusts a paired device", "Qt.Key_T && device.paired" in page and "device.trusted = !device.trusted" in page)
ok("Delete forgets a paired device", "Qt.Key_Delete" in page and "device.forget()" in page)
# changed (ADR 0349): the panel searches on its own while open; no S.
ok("ADR 0349: no S to look; the page holds the search", "Qt.Key_S" not in page and "BtSearch.hold(root)" in page)
ok("V makes this computer visible", "Qt.Key_V" in page and "adapter.discoverable = !adapter.discoverable" in page)
# changed (ADR 0212): hidden is the quiet default and goes unsaid
ok("this computer's name shows when visible", "Others can find" in page and "root.adapter.discoverable" in page)
# changed (ADR 0290): one card to a row, so a name never shortens.
card = page.split("component DeviceCard")[1].split("component DeviceRow")[0]
ok("ADR 0290 (#344 review): the busy line shows on a chosen card: the well sits under Feel", "z: -2" in card and "Feel {" in card and card.index("z: -2") < card.index("Theme.glassHover"))
ok("ADR 0290: connected devices are cards, one to a row", "component DeviceCard" in page and "columns: 1" in page and "model: root.on ? root.connected : []" in page)
ok("ADR 0290: a low battery shows in amber on its own card; no line repeats it", "card.lowBattery ? Theme.warning" in page and "summaryNote" not in page)
ok("ADR 0290: the headline, large, with the switch beside it; no title from the bar", "26 * Appearance.textScale" in page and "anchors.right: radio.left" in page and "visible: showBack" in page)
ok("ADR 0290: hairlines part the panel; one component for every panel", os.path.exists(os.path.join(root, "shell/components/Hairline.qml")) and page.count("Hairline {") == 3 and all("Hairline {" in rd("shell/panels/" + f.lower() + "/" + f + "Page.qml") for f in ["Battery", "Display", "Sound", "Wifi"]))
# Pressing T still says Trusted or Not trusted for a moment; a row no longer wears it.
ok("ADR 0290: a row says no 'Not trusted' and no 'Enter connects'", '!row.device.trusted ? "Not trusted"' not in page and '"Enter connects"' not in page and 'row.device ? root.word(row.device) : ""' in page)
ok("ADR 0290: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0290-the-bluetooth-panel-and-hairlines.md")) and "0290-the-bluetooth-panel-and-hairlines.md" in rd("docs/adr/README.md"))
ok("ADR 0212: where the sound plays comes from PipeWire", "Pipewire.defaultAudioSink" in page and "PwObjectTracker" in page and "Bt.isSound(" in page and '" · Sound plays here"' in page)
# changed (ADR 0290): it says Looking, without counting.
# changed (ADR 0349): opening searches for as long as the page is open
# (shell_bt_search_test.sh); devices showing only an address are not
# listed, and no longer counted.
ok("ADR 0349: devices showing only an address are not listed or counted", "Bt.named(d.name, d.deviceName)" in page and "Bt.unnamedNote(" not in page)
ok("ADR 0212: a device paired here connects right after", "root.pairing = d.address" in page and "root.pairing === modelData.address" in page and "modelData.connect()" in page)
ok("ADR 0212: Left and Right walk between cards", "next.device.connected" in page)
ok("ADR 0212: paired devices are headed Saved", 'text: "Saved"' in page)
ok("not trusted is said", "Not trusted" in page)
ok("the keyboard follows a device between groups", "root.chosen = device.address" in page and "function refind()" in page and "onActiveFocusItemChanged" in page)
# changed (ADR 0349): through the search service.
ok("looking stops when the panel closes", re.search(r"Component\.onDestruction: \{[^}]*BtSearch\.release\(root\)", page) is not None)
# changed (ADR 0290): no key hints row; the keys still work.
# changed (ADR 0349): S is gone; the search runs on its own.
ok("ADR 0290: no key hints row; T, Delete and V still work", "KeyHints" not in page and "Qt.Key_T" in page and "Qt.Key_Delete" in page and "Qt.Key_V" in page)

# ADR 0264: pairing goes through Simurvan's own agent, and the person.
agent = rd("shell/services/BtAgent.qml")
shellqml = rd("shell/shell.qml")
cli = rd("crates/simurvan-cli/src/main.rs")
rs = rd("crates/simurvan-cli/src/bt_agent.rs")
ok("ADR 0264: the shell runs the pairing agent", '["simurvan", "bluetooth", "agent"]' in agent and "stdinEnabled: true" in agent and "SplitParser" in agent)
ok("ADR 0264: the agent runs from the shell's start, not only with the panel", "BtAgent.ready;" in shellqml)
ok("ADR 0264: the agent is started again when it stops, waiting longer each time up to 5 minutes", "onExited:" in agent and "proc.running = true" in agent and "root.wait = Math.min(root.wait * 2, 300000)" in agent and "interval: root.wait" in agent)
ok("ADR 0264: a question opens the Bluetooth panel", 'Ui.open("bluetooth")' in agent)
ok("ADR 0264: answers go back as `<id> yes [value]` or `<id> no`", '" yes"' in agent and '" no"' in agent and "proc.write(" in agent)
ok("ADR 0264: BlueZ's cancel takes the question away", "m.cancel === 0 || root.question.id === m.cancel" in agent)
ok("ADR 0264: `simurvan bluetooth agent` exists", "Bluetooth(BluetoothCmd)" in cli and "bt_agent::run()" in cli)
ok("ADR 0264: it registers as BlueZ's default agent that shows and takes codes",
   '"RegisterAgent"' in rs and '"RequestDefaultAgent"' in rs and 'CAPABILITY: &str = "KeyboardDisplay"' in rs)
ok("ADR 0264: it answers every question BlueZ asks",
   all(f in rs for f in ["fn request_pin_code", "fn display_pin_code", "fn request_passkey", "fn display_passkey",
                          "fn request_confirmation", "fn request_authorization", "fn authorize_service", "fn cancel", "fn release"]))
ok("ADR 0264: it registers again after bluetoothd restarts", "receive_name_owner_changed_with_args" in rs)
ok("ADR 0264: the panel shows the code and asks Pair or Cancel",
   "BtAgent.question !== null" in page and "Bt.spacedCode(" in page and 'text: ask.q && (ask.q.ask === "service") ? "Allow" : "Pair"' in page and "BtAgent.answer(false)" in page)
ok("ADR 0264: a PIN or code is typed in the panel", "Bt.asksText(" in page and "Bt.typedOk(q, typed.text)" in page)
# changed (ADR 0349): pairing pauses the search service.
ok("ADR 0264: looking stops before pairing", page.find("BtSearch.pairing = true;\n            d.trusted = true;") > 0)
ok("ADR 0264: a failed pairing is said on its row", "function onPairingChanged()" in page and "Couldn't pair" in page)
ok("ADR 0264: Enter on Cancel cancels: the buttons never hand Enter to the question", "Keys.forwardTo: [ask]" not in page and page.count("Keys.onEscapePressed: ask.no()") == 2)
ok("ADR 0264: the device is kept before the answer takes the question away",
   0 < page.find("if (q.address) root.pairing = q.address;") < page.find("BtAgent.answer(true,"))
# changed (ADR 0349): the search service waits while a question is open.
ok("ADR 0264: a pairing question stops looking, and opening the panel for one does not start it",
   "a.discovering = false;" in agent and "BtAgent.question === null" in rd("shell/services/BtSearch.qml"))
ok("ADR 0264: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0264-bluetooth-pairs-through-the-person.md"))
   and "0264-bluetooth-pairs-through-the-person.md" in rd("docs/adr/README.md"))

# Greptile on #321: a pairing question keeps the keys, and the menu gives
# way to it.
bpage = rd("shell/panels/bluetooth/BluetoothPage.qml")
bagent = rd("shell/services/BtAgent.qml")
ok("the page's first stop is the question while one is asked, else the switch",
   "property Item first: ask.visible ? ask.target : radio" in bpage)
ok("the question's stop: the field, else Pair, else Done for a code only shown",
   "readonly property Item target: Bt.asksText(q) ? typed.input : q && q.show ? cancelButton : pairButton" in bpage
   and "id: cancelButton" in bpage and "ask.target.forceActiveFocus()" in bpage)
ok("a pairing question closes the menu before it opens the page",
   re.search(r"root\.question = m;\s*(//[^\n]*\n\s*)*Ui\.launcherOpen = false;\s*Ui\.open\(\"bluetooth\"\);", bagent) is not None)

# ADR 0272: the Bluetooth icon says the state, with no number.
bicon = rd("shell/components/BluetoothIcon.qml")
bcell = rd("shell/bar/BluetoothCell.qml")
ok("ADR 0272: one mode from the state: off, connected, searching, on",
   'readonly property string mode: !on ? "off" : connected ? "connected" : searching ? "searching" : "on"' in bicon)
ok("ADR 0272: connected, a dot on each side; searching, waves; off, faint with a line across",
   'fillColor: root.mode === "connected" ? root.color : "transparent"' in bicon
   and 'strokeColor: root.mode === "searching" ? root.color : "transparent"' in bicon
   and 'strokeColor: root.mode === "off" ? root.faint : root.color' in bicon and 'PathSvg { path: "M4 3L20 21" }' in bicon)
ok("ADR 0272: the bar's cell draws it from the adapter and the devices, with no number",
   "BluetoothIcon {" in bcell and "connected: root.connected > 0" in bcell and "searching: root.on && root.adapter.discovering" in bcell
   and "text: root.connected" not in bcell and "Label {" not in bcell)
ok("ADR 0272: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0272-the-bluetooth-icon-says-its-state.md"))
   and "0272-the-bluetooth-icon-says-its-state.md" in rd("docs/adr/README.md"))

print(f"shell bluetooth: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
