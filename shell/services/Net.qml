pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import "Traffic.js" as Traffic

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

    function refresh() {
        linkProc.running = true;
    }
    function runSpeed() {
        if (root.speedRunning)
            return;
        root.speedError = "";
        root.speedRunning = true;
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
            if (presets.length === 0)
                presetProc.running = true;
        } else {
            qr = null;
        }
    }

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
    Timer {
        interval: 10000
        running: root.watching && root.link !== null
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            if (root.link && root.link.gateway)
                gwPing.running = true;
            netPing.running = true;
        }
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
                try {
                    root.link = JSON.parse(text);
                } catch (e) {
                    root.link = null;
                }
                if (root.dnsApplied) {
                    root.dnsApplied = false;
                    root.pendingDns = "";
                }
            }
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
                try {
                    root.gatewayPing = JSON.parse(text);
                } catch (e) {}
            }
        }
    }
    Process {
        id: netPing
        command: ["simurvan", "net", "ping", "1.1.1.1"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.internetPing = JSON.parse(text);
                } catch (e) {}
            }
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
                try {
                    root.speed = JSON.parse(text);
                } catch (e) {}
            }
        }
        stderr: StdioCollector {
            onStreamFinished: root.speedError = text.trim().replace(/^error: /, "")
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
