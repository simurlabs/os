pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The network in use, for the Wi-Fi panel (ADR 0197). Nothing runs while
// the panel is closed. While it is open: the link (address, DNS, band)
// every 5 s through `simurvan net link`; the byte counters every second
// straight from /sys (no process), kept as 40 s of speed; a ping of the
// gateway and of 1.1.1.1 every 10 s. A speed test and the QR code only
// when asked.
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
    readonly property real down: downHistory.length ? downHistory[downHistory.length - 1] : 0
    readonly property real up: upHistory.length ? upHistory[upHistory.length - 1] : 0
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

    onWatchingChanged: {
        if (watching) {
            downHistory = [];
            upHistory = [];
            lastRx = -1;
            lastTx = -1;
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
        running: root.watching && root.link !== null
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

    function sample(file, which) {
        const v = Number(file.text().trim());
        if (isNaN(v))
            return;
        const last = which === "rx" ? root.lastRx : root.lastTx;
        if (last >= 0) {
            const h = (which === "rx" ? root.downHistory : root.upHistory).slice(-39);
            h.push(Math.max(0, v - last));
            if (which === "rx")
                root.downHistory = h;
            else
                root.upHistory = h;
        }
        if (which === "rx")
            root.lastRx = v;
        else
            root.lastTx = v;
    }
    FileView {
        id: rxFile
        path: root.link ? "/sys/class/net/" + root.link.device + "/statistics/rx_bytes" : ""
        printErrors: false
        onLoaded: root.sample(rxFile, "rx")
    }
    FileView {
        id: txFile
        path: root.link ? "/sys/class/net/" + root.link.device + "/statistics/tx_bytes" : ""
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
