pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import "Traffic.js" as Traffic
import "PortalLogic.js" as Logic

// The network in use, for the Wi-Fi panel (ADR 0197). While the panel is
// open: the link (address, DNS, band) every 5 s through `simurvan net
// link`; a ping of the gateway and of 1.1.1.1 every 10 s. A speed test and
// the QR code only when asked. The traffic (ADR 0271) is read all the time
// Wi-Fi is connected, open panel or not, so the graph is the last 40 s as
// they were, never started over when the panel opens: the byte counters
// once a second straight from /sys (two small file reads, no process),
// each speed the bytes over the real time between two reads.
Singleton {
    id: root

    property bool watching: false
    property var link: null
    property var presets: []
    property var gatewayPing: null
    property var internetPing: null
    property var speed: null
    property bool speedRunning: false
    property string speedError: ""
    property var qr: null
    property string qrError: ""
    // Whether qrencode is installed (it is not yet on aarch64): Share hides
    // without it.
    property bool qrAvailable: false
    property string dnsError: ""
    // Bytes a second, newest last, 40 readings.
    property var downHistory: []
    property var upHistory: []
    readonly property real down: Traffic.latest(downHistory)
    readonly property real up: Traffic.latest(upHistory)
    property real lastRx: -1
    property real lastTx: -1

    function rate(bps) {
        const bits = bps * 8;
        if (bits >= 1e6)
            return (bits / 1e6).toFixed(bits >= 1e8 ? 0 : 1) + " Mbit/s";
        if (bits >= 1e3)
            return Math.round(bits / 1e3) + " kbit/s";
        return Math.round(bits) + " bit/s";
    }
    function bytes(n) {
        if (n === null || n === undefined)
            return "";
        if (n >= 1e9)
            return (n / 1e9).toFixed(2) + " GB";
        if (n >= 1e6)
            return (n / 1e6).toFixed(1) + " MB";
        return Math.round(n / 1e3) + " kB";
    }

    // #348 review: every reading remembers the network it was started on;
    // one that ends after the network changed is dropped, never shown
    // under the new network's name.
    property string linkFor: ""
    property string speedFor: ""
    property bool linkAgain: false
    function refresh() {
        if (linkProc.running) {
            root.linkAgain = true;
            return;
        }
        root.linkFor = root.ssid;
        linkProc.running = true;
    }
    function runSpeed() {
        if (root.speedRunning)
            return;
        root.speedError = "";
        root.speedRunning = true;
        root.speedFor = root.ssid;
        speedProc.running = true;
    }
    function showQr() {
        root.qrError = "";
        qrProc.running = true;
    }
    // Arrows walk the presets; only where they stop is set.
    property string wantDns: ""
    // What the DNS row shows until the next reading after the change.
    property string pendingDns: ""
    property bool dnsApplied: false
    function setDns(servers) {
        root.wantDns = servers;
        root.pendingDns = servers;
        root.dnsError = "";
        dnsLater.restart();
    }

    // ADR 0331: the band. Which bands are offered and what each choice
    // means are PortalLogic.js's; the link says what the card and the
    // network have and the band the network is kept on. A choice is shown
    // at once while it applies (the network is joined again).
    property string wantBand: ""
    // What NetworkManager said when it refused a band, shown under the
    // control until the next choice or another network.
    property string bandError: ""
    // The network a band change was asked for: what comes back is said
    // only while that network is still the one in use.
    property string bandFor: ""
    readonly property string bandPin: root.wantBand !== "" ? root.wantBand : (root.link && root.link.band_pin ? root.link.band_pin : "auto")
    readonly property var bandOptions: root.link ? Logic.bandOptions(root.link.card_bands, root.link.network_bands, root.bandPin) : []
    readonly property string bandNote: Logic.bandNote(root.bandPin)
    function bandReading(signal) {
        return root.link ? Logic.bandReading(root.link.band, root.link.channel, signal) : "";
    }
    function setBand(id) {
        const arg = Logic.bandArg(id);
        if (arg === "" || arg === root.bandPin || bandProc.running)
            return;
        root.wantBand = arg;
        root.bandError = "";
        root.bandFor = root.ssid;
        bandProc.command = ["simurvan", "net", "band", arg];
        bandProc.running = true;
    }

    // The connected Wi-Fi interface, from NetworkManager, else the link.
    // The Wi-Fi interface to read (Traffic.pickDevice): a connected one
    // NetworkManager knows, none when it knows only disconnected ones.
    readonly property var wifiDevices: Networking.devices.values.filter(d => d.type === DeviceType.Wifi).map(d => ({
                name: d.name,
                connected: d.connected
            }))
    readonly property string device: Traffic.pickDevice(wifiDevices, link && link.device ? link.device : "")
    // A new interface, or none: the graph starts over, not before.
    onDeviceChanged: clearTraffic()
    function clearTraffic() {
        downHistory = [];
        upHistory = [];
        lastRx = -1;
        lastTx = -1;
    }
    property real lastRxAt: 0
    property real lastTxAt: 0

    onWatchingChanged: {
        if (watching) {
            refresh();
            pingNow();
            if (presets.length === 0)
                presetProc.running = true;
        } else {
            qr = null;
        }
    }

    // ADR 0294: the network in use (Status.wifiSsid: live from
    // NetworkManager, else the last list). The link and
    // a ping are read as soon as it changes (and at start), open panel or
    // not, so the panel opens on what is true now; what was measured on
    // another network is dropped at once, never shown for this one.
    readonly property string ssid: Status.wifiSsid
    // The network the numbers were measured on. Dropped only when another
    // network is in use: a moment without a word (NetworkManager still
    // loading, a blink) and back to the same network keeps them.
    property string measuredFor: ""
    onSsidChanged: {
        if (root.ssid === "" || root.ssid === root.measuredFor)
            return;
        root.measuredFor = root.ssid;
        root.link = null;
        root.gatewayPing = null;
        root.internetPing = null;
        root.speed = null;
        root.bandError = "";
        root.wantBand = "";
        root.speedError = "";
        connectSettle.restart();
    }
    // NetworkManager says connected a moment before the address is set.
    Timer {
        id: connectSettle
        interval: 1500
        onTriggered: {
            root.refresh();
            root.pingNow();
        }
    }
    Component.onCompleted: {
        // The DNS presets never change: read once, so the panel names the
        // DNS in use from its first frame.
        presetProc.running = true;
        if (root.ssid !== "") {
            root.measuredFor = root.ssid;
            refresh();
            pingNow();
        }
    }
    function pingNow() {
        if (root.ssid === "")
            return;
        if (root.link && root.link.gateway)
            root.pingGateway();
        // #348 review: a ping still running for another network does not
        // swallow this one: it runs again as soon as that one ends.
        if (netPing.running) {
            root.netPingAgain = true;
        } else {
            root.netPingFor = root.ssid;
            netPing.running = true;
        }
    }
    property bool gwPingAgain: false
    function pingGateway() {
        // #348 review: only a gateway this network has: never a stand-in
        // address under the router's name.
        if (!(root.link && root.link.gateway)) {
            root.gwPingAgain = false;
            return;
        }
        if (gwPing.running) {
            root.gwPingAgain = true;
            return;
        }
        root.gwPingFor = root.ssid;
        gwPing.running = true;
    }
    property bool netPingAgain: false
    // The network each ping was started on: a ping that ends after the
    // network changed says nothing about the new one.
    property string gwPingFor: ""
    property string netPingFor: ""

    Timer {
        interval: 5000
        running: root.watching
        repeat: true
        onTriggered: root.refresh()
    }
    Timer {
        interval: 1000
        running: root.device !== ""
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            rxFile.reload();
            txFile.reload();
        }
    }
    // While the panel is open, the delay is measured every 5 s.
    Timer {
        interval: 5000
        running: root.watching && root.ssid !== ""
        repeat: true
        onTriggered: root.pingNow()
    }
    Timer {
        id: dnsLater
        interval: 600
        onTriggered: dnsProc.running = true
    }

    // One reading of a counter (Traffic.js, ADR 0271).
    function sample(file, which) {
        const now = Date.now();
        if (which === "rx") {
            const c = Traffic.step({ history: root.downHistory, last: root.lastRx, at: root.lastRxAt }, file.text(), now);
            root.downHistory = c.history;
            root.lastRx = c.last;
            root.lastRxAt = c.at;
        } else {
            const c = Traffic.step({ history: root.upHistory, last: root.lastTx, at: root.lastTxAt }, file.text(), now);
            root.upHistory = c.history;
            root.lastTx = c.last;
            root.lastTxAt = c.at;
        }
    }
    FileView {
        id: rxFile
        path: root.device !== "" ? "/sys/class/net/" + root.device + "/statistics/rx_bytes" : ""
        printErrors: false
        onLoaded: root.sample(rxFile, "rx")
    }
    FileView {
        id: txFile
        path: root.device !== "" ? "/sys/class/net/" + root.device + "/statistics/tx_bytes" : ""
        printErrors: false
        onLoaded: root.sample(txFile, "tx")
    }

    Process {
        id: linkProc
        command: ["simurvan", "net", "link"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.linkFor !== root.ssid)
                    return;
                // ADR 0331: a band chosen is shown until a reading after it.
                if (!bandProc.running)
                    root.wantBand = "";
                // ADR 0294: a failed read keeps the last link.
                try {
                    root.link = JSON.parse(text);
                } catch (e) {}
                if (root.link && root.link.gateway && root.gatewayPing === null)
                    root.pingGateway();
                if (root.dnsApplied) {
                    root.dnsApplied = false;
                    root.pendingDns = "";
                }
            }
        }
        onExited: if (root.linkAgain) {
            root.linkAgain = false;
            root.refresh();
        }
    }
    Process {
        id: bandProc
        // Done: the choice stays shown until the next reading says it;
        // refused: the reading as it was, at once, and why.
        stderr: StdioCollector {
            onStreamFinished: {
                if (root.bandFor === root.ssid)
                    root.bandError = text.trim().replace(/^error: /, "");
            }
        }
        onExited: code => {
            if (code !== 0)
                root.wantBand = "";
            root.refresh();
        }
    }
    Process {
        id: presetProc
        command: ["simurvan", "net", "presets"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.presets = JSON.parse(text);
                } catch (e) {
                    root.presets = [];
                }
            }
        }
    }
    Process {
        id: gwPing
        command: ["simurvan", "net", "ping", root.link && root.link.gateway ? root.link.gateway : "127.0.0.1"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.gwPingFor !== root.ssid)
                    return;
                try {
                    root.gatewayPing = JSON.parse(text);
                } catch (e) {}
            }
        }
        onExited: if (root.gwPingAgain) {
            root.gwPingAgain = false;
            root.pingGateway();
        }
    }
    Process {
        id: netPing
        command: ["simurvan", "net", "ping", "1.1.1.1"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.netPingFor !== root.ssid)
                    return;
                try {
                    root.internetPing = JSON.parse(text);
                } catch (e) {}
            }
        }
        onExited: if (root.netPingAgain) {
            root.netPingAgain = false;
            root.pingNow();
        }
    }
    Process {
        id: dnsProc
        command: ["simurvan", "net", "dns", root.wantDns]
        stderr: StdioCollector {
            onStreamFinished: root.dnsError = text.trim().replace(/^error: /, "")
        }
        onExited: {
            root.dnsApplied = true;
            root.refresh();
        }
    }
    Process {
        id: speedProc
        command: ["simurvan", "net", "speed"]
        stdout: StdioCollector {
            onStreamFinished: {
                if (root.speedFor !== root.ssid)
                    return;
                try {
                    root.speed = JSON.parse(text);
                } catch (e) {}
            }
        }
        stderr: StdioCollector {
            onStreamFinished: if (root.speedFor === root.ssid)
                root.speedError = text.trim().replace(/^error: /, "")
        }
        onExited: root.speedRunning = false
    }
    Process {
        id: qrProc
        command: ["simurvan", "net", "qr"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.qr = JSON.parse(text);
                } catch (e) {
                    root.qr = null;
                }
            }
        }
        stderr: StdioCollector {
            onStreamFinished: root.qrError = text.trim().replace(/^error: /, "")
        }
    }
    Process {
        id: qrCheck
        running: true
        command: ["sh", "-c", "command -v qrencode"]
        onExited: (code, status) => root.qrAvailable = code === 0
    }
}
