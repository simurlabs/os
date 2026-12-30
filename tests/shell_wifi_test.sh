#!/usr/bin/env bash
# The Wi-Fi panel (ADR 0197), read from the files themselves:
#  - the network in use shows its ping and loss, live speed down and up,
#    address, gateway, DNS, band and data used, all from `simurvan net`;
#  - DNS presets come from the backend's own list, and every preset the
#    panel offers exists there;
#  - S runs a speed test, Q shows the join code, D goes to DNS, 1-9 connect,
#    and never while a field takes the text;
#  - nothing runs while the panel is closed but the byte counters (ADR
#    0271), read from /sys while Wi-Fi is connected, not by starting a
#    process every second;
#  - the Wi-Fi password reaches qrencode on stdin, never a command line;
#  - every `simurvan net` call the shell makes exists in the CLI;
#  - qrencode is installed.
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

page = rd("shell/panels/wifi/WifiPage.qml")
net = rd("shell/services/Net.qml")
rs = rd("crates/simurvan-status/src/net.rs")
cli = rd("crates/simurvan-cli/src/shell_cmds.rs")
base = rd("installer/packages/base.txt").split()
steps = rd("crates/simurvan-install-core/src/steps.rs")

for what, needle in [("ping", "Net.internetPing"), ("loss", "p.loss"), ("speed down", "Net.rate(Net.down)"),
                     ("speed up", "Net.rate(Net.up)"), ("address", "Net.link.ip"), ("gateway", "Net.link.gateway"),
                     ("DNS", "Net.link.dns"), ("band and channel (ADR 0331)", "Net.bandReading("),
                     ("data used", "Net.link.rx_bytes")]:
    ok(f"the network in use shows its {what}", needle in page)

presets = re.findall(r'\(\s*"([a-z0-9]+)",\s*"[^"]+",\s*&\[', rs)
rowq = rd("shell/panels/wifi/WifiRow.qml")
statusq = rd("shell/services/Status.qml")
ok("ADR 0279: each network shows the bar's Wi-Fi fan at its own signal, no stepped bars", "WifiIcon {" in rowq and "level: WifiRows.levelOf(row.net ? row.net.signal : 0)" in rowq and "SignalBars" not in rowq and "SignalBars" not in page and not os.path.exists(os.path.join(root, "shell/components/SignalBars.qml")))
# changed (ADR 0289): the switch sits beside the network; the fan is on its row.
ok("ADR 0289: the network in use, large, with the switch beside it", "26 * Appearance.textScale" in page and "anchors.right: radio.left" in page and "visible: showBack" in page)
ok("ADR 0289, 0297: the verdict says how good it is in plain words, no well; the delay is a tile", "color: Qt.alpha(root.qualityColor, 0.14)" not in page and "Math.round(p.avg_ms) + \" ms\"" in page and "root.quality.word + \". \" + root.quality.note" in page)
# changed (ADR 0331): the band has its own row in Details, the rate its cell.
ok("ADR 0289, 0331: no line of numbers; band and rate in Details", "Net.link.band ? Net.link.band" not in page.split("id: details")[0] and '["Rate", Net.link.rate_mbps' in page and "BandChoice {" in page and "Logic.bandReading(root.link.band, root.link.channel, signal)" in net)
ok("ADR 0289: no graph; the live rates beside the pill", "FlowGraph" not in page and not os.path.exists(os.path.join(root, "shell/components/FlowGraph.qml")))
ok("ADR 0289: no key hints row", "KeyHints" not in page and "root.hints" not in page)
ok("ADR 0289: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0289-the-wifi-panel-only-what-is-needed.md"))
   and "0289-the-wifi-panel-only-what-is-needed.md" in rd("docs/adr/README.md"))
ok("ADR 0279: the rows' levels are the bar's", "return s >= 67 ? 3 : s >= 34 ? 2 : 1;" in statusq)
ok("the backend has the Cloudflare, Google, Quad9 and AdGuard presets",
   all(p in presets for p in ["cloudflare", "google", "quad9", "adguard"]))
ok("the panel takes its presets from the backend, not a list of its own",
   "Net.presets.map" in page and not re.search(r'"(1\.0\.0\.1|8\.8\.8\.8|9\.9\.9\.9)"', page + net))
ok("Auto and your own servers are offered too", 'id: "auto"' in page and 'id: "custom"' in page)

guard = "!root.typing"
for key, call in [("S", "Net.runSpeed()"), ("Q", "Net.showQr()"), ("D", "dns.forceActiveFocus()")]:
    m = re.search(r'Qt\.Key_' + key + r'\b[^\n]*', page)
    ok(f"{key} works from anywhere on the page, but not while typing", bool(m) and guard in m.group(0) and call in page)
ok("1-9 connect, not while typing", "Qt.Key_1" in page and "!root.typing" in page)
ok("typing in the DNS field counts as typing", "dnsField.input.activeFocus" in page)

# changed (ADR 0294): besides, one link read and one ping when the network in use changes (a one-shot timer).
ok("nothing repeats while the panel is closed but the byte counters (ADR 0271)",
   all(("running: root.watching" in t) or ('running: root.device !== ""' in t and "rxFile.reload()" in t) for t in re.findall(r'Timer \{[^}]*\}', net) if "interval: 600" not in t and "id: connectSettle" not in t)
   and "repeat" not in re.search(r'Timer \{\s*id: connectSettle[^}]*\}', net).group(0)
   and sum('running: root.device !== ""' in t for t in re.findall(r'Timer \{[^}]*\}', net)) == 1)
ok("the panel starts and stops watching", "Net.watching = true" in page and "Net.watching = false" in page)
ok("the byte counters come from /sys, not a process", "/statistics/rx_bytes" in net and "FileView" in net)
ok("arrows through the presets set only where they stop", "dnsLater.restart()" in net and "interval: 600" in net)

ok("the password goes to qrencode on stdin", re.search(r'run\(\s*"qrencode",\s*&\[[^\]]*\],\s*Some\(text\.as_bytes\(\)\)', rs) is not None)
ok("no password on a command line", not re.search(r'"qrencode",\s*&\[[^\]]*(psk|text)', rs))
ok("a ping takes an address only", re.search(r'target\s*\.parse\(\)', rs) is not None)

calls = set(re.findall(r'\["simurvan", "net", "([a-z]+)"', net))
subs = {m.lower() for m in re.findall(r'^\s+([A-Z][a-z]+)(?: \{[^}]*\})?,\s*$', cli.split("pub enum NetCmd")[1].split("}\n")[0] if "pub enum NetCmd" in cli else "", re.M)}
ok("every `simurvan net` call the shell makes exists", bool(calls) and calls <= subs)
# qrencode is installed with the base tools, not from base.txt: base.txt is
# also the aarch64 copy's roots, and the aarch64 lock does not carry it yet.
ok("qrencode is installed", '"qrencode"' in rd("crates/simurvan-system/src/baseline.rs").split("pub const BASE_TOOLS")[1].split("];")[0])
ok("qrencode is not an aarch64 root until the lock carries it", "qrencode" not in base)
ok("the shell knows whether qrencode is there", "property bool qrAvailable" in net and "command -v qrencode" in net)
ok("Share shows only where qrencode is", re.search(r'id: shareRow[^}]*visible: root\.activeNet !== null && Net\.qrAvailable', page, re.S) is not None)
ok("Q makes no code without qrencode", "event.key === Qt.Key_Q && !root.typing && root.activeNet !== null && Net.qrAvailable" in page)

# ADR 0211: the answer in words, one graph, tools as tiles, Saved first.
tile = rd("shell/components/ToolTile.qml")
row = rd("shell/panels/wifi/WifiRow.qml")
ok("0211: the summary says in words how good the connection is", "root.quality.word" in page and "root.quality.note" in page)
for t in ["speedRow", "shareRow", "dns", "detailsRow"]:
    ok(f"0211: {t} is a tile", re.search(r"ToolTile \{\s*id: " + t + r"\b", page) is not None)
ok("0211: a tile shows its key only once the keyboard is in use", "visible: Ui.keysShown && root.key" in tile)
ok("0211: one drawer at a time", 'property string drawer: ""' in page and "showQr: drawer === \"share\"" in page and "showDetails: drawer === \"details\"" in page)
ok("0211: I opens Details, not while typing", re.search(r"Qt\.Key_I && !root\.typing", page) is not None)
ok("0211: Left and Right walk the tiles, not while typing", "root.tiles.indexOf(root.Window.activeFocusItem) >= 0" in page and "Qt.Key_Left || event.key === Qt.Key_Right) && !root.typing" in page)
ok("0211: DNS choices are chips, from the backend", "id: dnsChips" in page and "model: root.dnsOptions" in page)
rows = rd("shell/services/WifiRows.js")
ok("0211: saved networks come first, the one in use at the top (WifiRows.rows, run in shell_logic_test.sh)",
   "WifiRows.rows(root.nets)" in page and "all.filter(n => n.active)" in rows
   and ".concat(all.filter(n => !n.active && saved(n)), all.filter(n => !saved(n)))" in rows)
ok("0211: the groups are headed Saved and In range", '"Saved"' in page and '"In range"' in page and "property string heading" in row)
# changed (ADR 0289): no lock says open; the one in use wears a check.
ok("ADR 0289 (#343 review): a screen reader hears which network is in use", 'net.active ? "In use, " : ""' in row and 'row.busy ? "Connecting, "' in row)
ok("ADR 0289: an open network has no lock; the one in use a check", 'row.net.security !== "open"' in row and 'name: "check"' in row and '"Open"' not in row and '"In use"' not in row)

# ADR 0268: the bar's Wi-Fi icon is a fan, the same shape in every state.
icon = rd("shell/components/WifiIcon.qml")
status = rd("shell/services/Status.qml")
bar = rd("shell/bar/Bar.qml")
ok("ADR 0268: the icon is a fan, faint whole, lit as far as the signal reaches",
   "function fan(r)" in icon and "readonly property var radii: [0, 7, 11.75, 16.5]" in icon and "root.fan(root.radii[3])" in icon and "root.radii[Math.max(1, Math.min(3, root.level))]" in icon)
ok("ADR 0268: off, the same fan, its outline alone, with one line across it",
   'fillColor: root.off ? "transparent" : root.faint' in icon and "strokeColor: root.off ? root.color : root.faint" in icon
   and 'strokeColor: root.off ? root.color : "transparent"' in icon and 'PathSvg { path: "M4 3L20 21" }' in icon and "wifi-off" not in icon)
ok("ADR 0268: nothing else on it (no band)", "band" not in icon and "wifiBand" not in status and "band:" not in bar)
ok("ADR 0268: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0268-the-wifi-icon-is-a-fan.md"))
   and "0268-the-wifi-icon-is-a-fan.md" in rd("docs/adr/README.md"))

# ADR 0294: the panel opens on what is true, at once.
status = rd("shell/services/Status.qml")
traffic = rd("shell/services/Traffic.js")
ok("ADR 0294: the network in use is NetworkManager's live word, not the last scan", "readonly property var nets: WifiRows.withLive(Status.networks, Status.liveWifi)" in page and "root.nets.find(n => n.active)" in page and "WifiRows.rows(root.nets)" in page and "Status.networks.find(" not in page)
ok("ADR 0294: the list is read before the panel opens and when the network changes", "Component.onCompleted: scan(false)" in status and "onLiveSsidChanged: scan(false)" in status and 'readonly property string liveSsid: liveWifi !== null && liveWifi.ssid ? liveWifi.ssid : ""' in status)
ok("ADR 0294: a scan asked for while one runs runs after it; a failed read keeps the list", "root.scanAgain = true;" in status and "root.scan(again);" in status and "catch (e) {}" in status and "catch (e) { root.networks = []; }" not in status)
ok("ADR 0294: the tools stand from the first frame when connected", page.count("visible: root.activeNet !== null") >= 2 and "visible: Net.link !== null\n" not in page and "!root.typing && Net.link" not in page)
ok("ADR 0294: link and ping read when the network changes and at start, the old network's numbers dropped", "readonly property string ssid: Status.wifiSsid" in net and "readonly property string wifiSsid: {" in status and "if (liveSsid !== \"\") return liveSsid;" in status and "onSsidChanged: {" in net and "if (root.ssid === \"\" || root.ssid === root.measuredFor)" in net and "root.internetPing = null;" in net and "connectSettle.restart();" in net and "presetProc.running = true;\n        if (root.ssid !== \"\") {" in net)
ok("ADR 0294: a ping that ends after the network changed is not shown", "if (root.netPingFor !== root.ssid)" in net and "if (root.gwPingFor !== root.ssid)" in net and "root.netPingFor = root.ssid;" in net)
ok("ADR 0294: the delay every 5 s while open, at once on opening", "interval: 5000\n        running: root.watching && root.ssid !== \"\"" in net and "pingNow();" in net)
ok("ADR 0294: the DNS tile does not guess before the link and presets are read", '(Net.link === null && Net.pendingDns === "" && !root.customDns) || root.dnsOptions.findIndex(o => o.id === root.dnsNow) < 0 ? "…"' in page)
ok("ADR 0294: a failed link read keeps the last link", "root.link = JSON.parse(text);\n                } catch (e) {}" in net)
ok("ADR 0294: while measuring, the line's real rate; after, the answer in true digits", "Traffic.liveSpeed(Net.down, Net.up)" in page and "Traffic.speedWords(Net.speed.down_mbps, Net.speed.up_mbps)" in page and '"Measuring…"' not in page)
ok("ADR 0294: the speed test probes, then measures only while bytes move", "fn transfer_rate" in rs and "fn sized_for" in rs and "%{time_starttransfer}" in rs and "%{time_pretransfer}" in rs and "bytes=25000000" not in rs)
wrow = rd("shell/panels/wifi/WifiRow.qml")
ok("#348 review: a link or speed read that ends after the network changed is dropped", "root.linkFor = root.ssid;" in net and "if (root.linkFor !== root.ssid)" in net and "root.speedFor = root.ssid;" in net and "if (root.speedFor !== root.ssid)" in net and "onStreamFinished: if (root.speedFor === root.ssid)" in net)
ok("#348 review: a ping or link read asked for while one runs runs right after it", "root.netPingAgain = true;" in net and "root.gwPingAgain = true;" in net and "root.linkAgain = true;" in net and net.count("onExited: if (root.") >= 3)
ok("#348 review: the router is pinged only at its own address, never a stand-in", "if (!(root.link && root.link.gateway)) {\n            root.gwPingAgain = false;\n            return;\n        }" in net)
ok("#348 review: no lock on a row whose security is not read yet", "visible: row.net && !!row.net.security && row.net.security !== \"open\" && !row.armed && !row.busy" in wrow)
ok("#348 review: the estimate starts small and grows, so a slow line is measured", "fn estimate(" in rs and "estimate(|n| download(host, n), 100_000, 10_000_000)" in rs and "estimate(|n| upload(host, n), 50_000, 5_000_000)" in rs and "fn a_slow_line_is_measured_not_failed" in rs)
ok("ADR 0294: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0294-the-wifi-panel-opens-on-what-is-true.md"))
   and "0294-the-wifi-panel-opens-on-what-is-true.md" in rd("docs/adr/README.md"))

# ADR 0297: the Wi-Fi panel, calm, as Battery.
tile = rd("shell/components/ToolTile.qml")
ok("ADR 0297: four readings in one row of equal tiles: signal, delay, down, up", "id: glance" in page and '"Signal"]' in page and '"Delay"]' in page and '"Down"]' in page and '"Up"]' in page and "width: (glance.width - glance.spacing * (glance.items.length - 1)) / glance.items.length" in page)
ok("ADR 0297: no rates beside the verdict, no signal bar", "The live rates beside the pill" not in page and "implicitHeight: 6" not in page)
ok("ADR 0297: the tools are one-line buttons; a tool holding something shows it in place of its name", page.count("compact: true") == 4 and "property bool compact: false" in tile and "text: root.value !== \"\" ? root.value : root.title" in tile and "implicitHeight: compact ? 42 : 66" in tile and '"Show code"' not in page and ': "Measure"' not in page)
wrow0297 = rd("shell/panels/wifi/WifiRow.qml")
ok("ADR 0297: the network in use stays the first row under Saved; no ✕ at the top", "model: root.listed" in page and "summaryHover" not in page and "Qt.Key_Delete" not in page)
ok("ADR 0297: pointing at the saved row in use shows a round ✕ in place of its check; a click forgets it", "id: hover" in wrow0297 and "visible: row.net && row.net.active && row.net.known && (hover.hovered && !Ui.keysShown) && !row.busy && !row.armed" in wrow0297 and "radius: width / 2" in wrow0297 and "implicitWidth: 15" in wrow0297 and "border.width: (xHover.hovered && !Ui.keysShown) ? 1 : 0" in wrow0297 and "onClicked: Status.forget(row.net.ssid)" in wrow0297 and "!forgetX.visible" in wrow0297)
ok("ADR 0297, 0298: a Wi-Fi row under the pointer wears the shell's glass, its soft edge not cut at the sides", "Theme.glassHover" in rd("shell/components/Feel.qml") and "Theme.glassEdge" in rd("shell/components/Feel.qml") and "bleed: Theme.rowBleed" in page and "x: root.bleed" in rd("shell/components/ScrollList.qml"))
ok("ADR 0297: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0297-the-wifi-panel-at-a-glance.md"))
   and "0297-the-wifi-panel-at-a-glance.md" in rd("docs/adr/README.md"))

# #352 review: nothing runs beneath or out of anything.
tt = rd("shell/components/ToolTile.qml")
ok("#352: a compact tool's value stays inside its button, shortened with an ellipsis", "width: Math.min(implicitWidth, root.width - 16 - 16 - 7)" in tt and "elide: Text.ElideRight" in tt and "compactRow.width" not in tt)
ok("#352: a network's name never runs beneath the ✕", "forgetX.visible ? forgetX.left" in wrow0297.split("id: tail")[1].split("text:")[0])
# ADR 0304: the armed network is the page's, by name: the live signal makes
# the rows again, and the second Delete must still forget (the ISO E2E's
# "forget by the panel's keys" failed on main 68aebdc and 64467d3).
r0304 = rd("shell/panels/wifi/WifiRow.qml")
p0304 = rd("shell/panels/wifi/WifiPage.qml")
ok("ADR 0304: a Wi-Fi row keeps no armed state or timer of its own; it asks the page", "signal arm" in r0304 and "signal disarm" in r0304 and "Timer" not in r0304 and "row.armed = " not in r0304 and "armed = false" not in r0304)
ok("ADR 0304: the page keeps the armed network by its name, three seconds, and drops it for another row", 'property string armed: ""' in p0304 and 'armed: root.armed !== "" && modelData.ssid === root.armed' in p0304 and "onArm: {" in p0304 and "interval: 3000" in p0304.split("property string armed")[1] and "onChosenChanged: if (root.chosen !== root.armed)" in p0304)
ok("ADR 0304: the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0304-a-wifi-row-stays-armed-when-the-rows-are-made-again.md")) and "0304-a-wifi-row-stays-armed-when-the-rows-are-made-again.md" in rd("docs/adr/README.md"))
n = len(fails)
print(f"shell wifi: {passed[0]} passed, {n} failed")
sys.exit(1 if fails else 0)
PY
rc=$?
exit $rc
