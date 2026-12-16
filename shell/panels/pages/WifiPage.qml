import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Wi-Fi (ADR 0197, 0204), calm and whole (ADR 0200). The answer first: the
// network in use, large, with how quick it answers and its band. Under it
// its live speed, then rows: DNS (Left and Right step through Automatic,
// the presets and your own), Speed test, Share (a code a phone joins from)
// and Details (address, gateway, DNS server, data used). Then the networks
// in range, each a plain row: 1 to 9 connect from anywhere, Enter connects,
// Delete twice forgets a saved one. A password or a work or school sign-in
// (ADR 0187) is asked right here. R looks again. Ctrl+H shows a password.
FocusScope {
    id: root
    property Item first: Ui.wifiTarget !== "" ? (hidden ? ssidField.input : (Ui.wifiEnterprise ? userField.input : passField.input)) : radio
    property bool showDetails: false
    property string eap: "peap"
    property bool hidden: false
    readonly property int preferredWidth: 480
    property bool showQr: false
    property bool customDns: false
    Component.onCompleted: {
        Status.scan(true);
        Net.watching = true;
    }
    Component.onDestruction: {
        Net.watching = false;
        Ui.wifiTarget = "";
        Ui.wifiEnterprise = false;
    }
    readonly property var activeNet: Status.networks.find(n => n.active) || null
    readonly property var others: Status.networks.filter(n => !n.active)
    readonly property bool typing: passField.input.activeFocus || ssidField.input.activeFocus || userField.input.activeFocus || domainField.input.activeFocus || dnsField.input.activeFocus
    implicitHeight: col.implicitHeight

    // A network chosen in the list asks for its password right here.
    Connections {
        target: Ui
        function onWifiTargetChanged() {
            if (Ui.wifiTarget !== "")
                Qt.callLater(() => (Ui.wifiEnterprise ? userField : passField).input.forceActiveFocus());
        }
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_R && !root.typing) {
            Status.scan(true);
            event.accepted = true;
        } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9 && !root.typing) {
            const row = rows.itemAt(event.key - Qt.Key_1);
            if (row) {
                row.forceActiveFocus();
                row.activated();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_S && !root.typing && Net.link) {
            Net.runSpeed();
            event.accepted = true;
        } else if (event.key === Qt.Key_Q && !root.typing && Net.link && Net.qrAvailable) {
            root.showQr = !root.showQr;
            if (root.showQr)
                Net.showQr();
            event.accepted = true;
        } else if (event.key === Qt.Key_D && !root.typing && Net.link) {
            dns.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.showDetails) {
            root.showDetails = false;
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.showQr) {
            root.showQr = false;
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && (Ui.wifiTarget !== "" || root.hidden)) {
            cancel();
            event.accepted = true;
        }
    }

    function cancel() {
        Ui.wifiTarget = "";
        Ui.wifiEnterprise = false;
        root.hidden = false;
        passField.text = "";
        ssidField.text = "";
        userField.text = "";
        domainField.text = "";
        radio.forceActiveFocus();
    }
    function submit() {
        const ssid = root.hidden ? ssidField.text.trim() : Ui.wifiTarget;
        if (ssid === "")
            return;
        // An empty field is no password: an open hidden network takes none,
        // and Status.connect pipes any string, even "" (audit UI-11).
        root.asked = ssid;
        if (Ui.wifiEnterprise) {
            if (userField.text.trim() === "") {
                userField.input.forceActiveFocus();
                return;
            }
            Status.connect(ssid, passField.text, {
                identity: userField.text.trim(),
                eap: root.eap,
                domain: domainField.text.trim()
            });
        } else {
            Status.connect(ssid, passField.text !== "" ? passField.text : undefined);
        }
        passField.text = "";      // never kept in the UI
        Ui.wifiTarget = "";
        Ui.wifiEnterprise = false;
        root.hidden = false;
        radio.forceActiveFocus();
    }

    // ADR 0200: what just happened is said where the eye already is.
    // The network asked for, until it is the one in use.
    property string asked: ""
    onActiveNetChanged: {
        if (root.activeNet && root.activeNet.ssid === root.asked) {
            summary.say("Connected");
            root.asked = "";
        }
    }

    // The networks are made again on every scan: the keyboard follows the
    // chosen one, and never falls off the panel (ADR 0200).
    property string chosen: ""
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                root.refind();
        }
    }
    function refind() {
        Qt.callLater(() => {
            if (root.focusInside())
                return;
            for (let i = 0; i < rows.count; i++) {
                const it = rows.itemAt(i);
                if (it && it.net && it.net.ssid === root.chosen) {
                    it.forceActiveFocus();
                    return;
                }
            }
            (rows.count > 0 ? rows.itemAt(0) : radio).forceActiveFocus();
        });
    }

    readonly property var dnsOptions: [
        {
            id: "auto",
            label: "Automatic"
        }
    ].concat(Net.presets.map(p => ({
                id: p.id,
                label: p.name
            }))).concat([
        {
            id: "custom",
            label: "Your own"
        }
    ])
    readonly property string dnsNow: root.customDns ? "custom" : Net.pendingDns !== "" ? (Net.pendingDns.indexOf(".") >= 0 || Net.pendingDns.indexOf(":") >= 0 ? "custom" : Net.pendingDns) : (Net.link ? Net.link.dns_mode : "auto")
    readonly property int dnsAt: Math.max(0, root.dnsOptions.findIndex(o => o.id === root.dnsNow))

    // The keys the chosen row takes, named for what they do.
    readonly property var hints: {
        if (root.typing)
            return [["Enter", "Connect"], ["Esc", "Cancel"]];
        const h = [];
        const f = root.Window.activeFocusItem;
        if (f && f.net) {
            if (!f.net.active)
                h.push(["Enter", "Connect"]);
            if (f.net.known)
                h.push(["Del", "Forget"]);
        } else if (speedRow.activeFocus)
            h.push(["Enter", "Measure"]);
        else if (shareRow.activeFocus)
            h.push(["Enter", root.showQr ? "Hide code" : "Show code"]);
        else if (detailsRow.activeFocus)
            h.push(["Enter", root.showDetails ? "Hide details" : "Details"]);
        else if (dns.activeFocus)
            h.push(["←→", "Change"]);
        else if (radio.activeFocus)
            h.push(["Space", Status.wifi && Status.wifi.enabled ? "Turn off" : "Turn on"]);
        if (Status.wifi && Status.wifi.enabled)
            h.push(...(f && f.net ? [] : [["1–9", "Connect"]]), ["R", "Look again"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            title: "Wi-Fi"
            onBack: Ui.back()
            Toggle {
                id: radio
                label: "Wi-Fi"
                on: Status.wifi !== null && Status.wifi.enabled
                onToggled: Status.setWifi(!on)
            }
        }

        // The answer first: the network in use, and how it answers.
        Item {
            id: summary
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            implicitHeight: sumName.implicitHeight + sumLine.implicitHeight + 4
            property string said: ""
            function say(t) {
                said = t;
                sayTimer.restart();
            }
            Timer {
                id: sayTimer
                interval: 1800
                onTriggered: summary.said = ""
            }
            SignalBars {
                id: sumBars
                anchors.right: parent.right
                anchors.verticalCenter: sumName.verticalCenter
                visible: root.activeNet !== null
                signal: root.activeNet ? root.activeNet.signal : 0
                barWidth: 5
                tall: 22
                spacing: 3
            }
            Label {
                id: sumName
                anchors.left: parent.left
                anchors.right: sumBars.left
                anchors.rightMargin: 12
                text: root.activeNet ? root.activeNet.ssid : "Not connected"
                font.pixelSize: Math.round(24 * Appearance.textScale)
                font.weight: Font.DemiBold
                color: root.activeNet ? Theme.text : Theme.subtext
            }
            Label {
                id: sumLine
                anchors.top: sumName.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                readonly property var p: Net.internetPing
                text: Status.wifiError !== "" ? Status.wifiError : summary.said !== "" ? "✓ " + summary.said : Status.wifiBusy !== "" ? "Connecting to " + Status.wifiBusy + "…" : !root.activeNet ? "Pick a network: 1 to 9" : [p ? (p.avg_ms !== null ? Math.round(p.avg_ms) + " ms" : "No reply") : "", Net.link && Net.link.band ? Net.link.band : "", Net.link && Net.link.rate_mbps ? Net.link.rate_mbps + " Mbit/s" : "", Format.security(root.activeNet)].filter(x => x).join(" · ")
                small: true
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                color: Status.wifiError !== "" ? Theme.danger : summary.said !== "" ? Theme.success : p && p.avg_ms === null ? Theme.warning : Theme.muted
            }
            // Busy: the same running line every row uses.
            Feel {
                busy: Status.wifiBusy !== ""
                anchors.bottomMargin: -6
            }
        }

        // Live speed, down and up.
        Row {
            Layout.fillWidth: true
            Layout.topMargin: 10
            Layout.bottomMargin: 6
            spacing: 16
            visible: root.activeNet !== null && Status.wifi !== null && Status.wifi.enabled
            Spark {
                width: (parent.width - 16) / 2
                label: "DOWN"
                value: Net.rate(Net.down)
                history: Net.downHistory
                color: Theme.accent
            }
            Spark {
                width: (parent.width - 16) / 2
                label: "UP"
                value: Net.rate(Net.up)
                history: Net.upHistory
                color: Theme.turquoise
            }
        }

        // DNS: Left and Right step; Net.setDns waits until they stop.
        PanelRow {
            id: dns
            Layout.fillWidth: true
            visible: Net.link !== null
            icon: "globe"
            title: "DNS"
            detail: Net.dnsError !== "" ? Net.dnsError : ""
            value: root.dnsOptions[root.dnsAt] ? root.dnsOptions[root.dnsAt].label : ""
            valueColor: Net.dnsError !== "" ? Theme.danger : root.dnsNow !== "auto" ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            atStart: root.dnsAt <= 0
            atEnd: root.dnsAt >= root.dnsOptions.length - 1
            onStepped: by => {
                const o = root.dnsOptions[root.dnsAt + by];
                if (!o)
                    return;
                if (o.id === "custom")
                    root.customDns = true;
                else {
                    root.customDns = false;
                    Net.setDns(o.id);
                }
            }
            onActivated: if (root.customDns)
                dnsField.input.forceActiveFocus()
        }
        Field {
            id: dnsField
            Layout.fillWidth: true
            visible: root.customDns || (Net.link !== null && Net.link.dns_mode === "custom")
            placeholder: "Servers, e.g. 10.0.0.53, 9.9.9.9"
            onAccepted: {
                if (text.trim() !== "") {
                    Net.setDns(text.trim());
                    root.customDns = false;
                    dns.forceActiveFocus();
                    dns.say("Set");
                }
            }
        }

        PanelRow {
            id: speedRow
            Layout.fillWidth: true
            visible: Net.link !== null
            icon: "gauge"
            title: "Speed test"
            busy: Net.speedRunning
            value: Net.speedRunning ? "Measuring…" : Net.speedError !== "" ? "Failed" : Net.speed ? "↓ " + Net.speed.down_mbps + "  ↑ " + Net.speed.up_mbps + " Mbit/s" : "About 15 s"
            valueColor: Net.speedError !== "" ? Theme.danger : Net.speed && !Net.speedRunning ? Theme.text : (selected ? Theme.accent : Theme.subtext)
            onActivated: Net.runSpeed()
        }

        PanelRow {
            id: shareRow
            Layout.fillWidth: true
            visible: Net.link !== null && Net.qrAvailable
            icon: "qr"
            title: "Share"
            detail: "a code a phone joins from"
            value: root.showQr ? "Hide" : "Show"
            onActivated: {
                root.showQr = !root.showQr;
                if (root.showQr)
                    Net.showQr();
            }
        }
        // The code (Q), built only when asked.
        Item {
            Layout.fillWidth: true
            visible: root.showQr
            implicitHeight: qrLoader.item ? qrLoader.item.height + 12 : 0
            Loader {
                id: qrLoader
                width: parent.width
                active: root.showQr
                sourceComponent: Item {
                    width: qrLoader.width
                    height: Math.max(qrBox.height, qrNote.implicitHeight)
                    QrCode {
                        id: qrBox
                        anchors.left: parent.left
                        rows: Net.qr ? Net.qr.rows : []
                        module: 4
                        visible: Net.qr !== null
                    }
                    Label {
                        id: qrNote
                        anchors.left: qrBox.visible ? qrBox.right : parent.left
                        anchors.leftMargin: qrBox.visible ? 16 : 0
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        wrapMode: Text.Wrap
                        elide: Text.ElideNone
                        small: true
                        text: Net.qrError !== "" ? Net.qrError : Net.qr ? "Point a phone's camera here to join " + Net.qr.ssid + "." : "Making the code…"
                        color: Net.qrError !== "" ? Theme.danger : Theme.subtext
                    }
                }
            }
        }

        PanelRow {
            id: detailsRow
            Layout.fillWidth: true
            visible: Net.link !== null
            icon: "info"
            title: "Details"
            value: Net.link && Net.link.ip ? Net.link.ip : "No address"
            onActivated: root.showDetails = !root.showDetails
        }
        // Everything else about the link, on Enter.
        ColumnLayout {
            id: details
            Layout.fillWidth: true
            Layout.leftMargin: 26
            Layout.bottomMargin: 6
            spacing: 4
            visible: root.showDetails && Net.link !== null
            readonly property var p: Net.internetPing
            Repeater {
                model: Net.link && root.showDetails ? [["Gateway", Net.link.gateway ? Net.link.gateway + (Net.gatewayPing && Net.gatewayPing.avg_ms !== null ? "  " + Math.round(Net.gatewayPing.avg_ms) + " ms" : "") : "None"], ["DNS server", Net.link.dns.length ? Net.link.dns[0] : "None"], ["Loss", details.p ? Math.round(details.p.loss) + "%" + (details.p.jitter_ms !== null ? "  ±" + Math.round(details.p.jitter_ms) + " ms" : "") : "…"], ["Channel", Net.link.channel ? String(Net.link.channel) : "None"], ["Used", Net.link.rx_bytes !== null ? "↓ " + Net.bytes(Net.link.rx_bytes) + "  ↑ " + Net.bytes(Net.link.tx_bytes) : "None"]] : []
                Item {
                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: 20
                    Label {
                        anchors.left: parent.left
                        text: modelData[0]
                        small: true
                        color: Theme.muted
                    }
                    Label {
                        anchors.right: parent.right
                        width: parent.width - 100
                        horizontalAlignment: Text.AlignRight
                        elide: Text.ElideLeft
                        text: modelData[1]
                        small: true
                        font.features: {
                            "tnum": 1
                        }
                        color: Theme.text
                    }
                }
            }
        }

        // A password, or a work or school sign-in, asked right here.
        ColumnLayout {
            id: prompt
            Layout.fillWidth: true
            Layout.topMargin: 8
            visible: Ui.wifiTarget !== "" || root.hidden
            spacing: 8
            Label {
                Layout.fillWidth: true
                text: root.hidden ? "Connect to a hidden network" : (Ui.wifiEnterprise ? ("Sign in to " + Ui.wifiTarget) : ("Password for " + Ui.wifiTarget))
                strong: true
            }
            Field {
                id: ssidField
                Layout.fillWidth: true
                visible: root.hidden
                placeholder: "Network name"
                onAccepted: passField.input.forceActiveFocus()
            }
            Field {
                id: userField
                Layout.fillWidth: true
                visible: Ui.wifiEnterprise && !root.hidden
                placeholder: "User name"
                onAccepted: passField.input.forceActiveFocus()
            }
            Field {
                id: passField
                Layout.fillWidth: true
                secret: true
                placeholder: "Password"
                onAccepted: Ui.wifiEnterprise ? domainField.input.forceActiveFocus() : root.submit()
            }
            Segmented {
                Layout.fillWidth: true
                visible: Ui.wifiEnterprise && !root.hidden
                label: "Sign-in method"
                options: [
                    {
                        id: "peap",
                        label: "PEAP"
                    },
                    {
                        id: "ttls",
                        label: "TTLS"
                    }
                ]
                current: root.eap
                onChosen: id => root.eap = id
            }
            Field {
                id: domainField
                Layout.fillWidth: true
                visible: Ui.wifiEnterprise && !root.hidden
                placeholder: "Server domain (optional), e.g. radius.example.org"
                onAccepted: root.submit()
            }
            Label {
                Layout.fillWidth: true
                visible: Ui.wifiEnterprise && !root.hidden
                text: domainField.text.trim() === "" ? "Without the server's domain its certificate is not checked." : "The server must prove it is " + domainField.text.trim() + "."
                color: domainField.text.trim() === "" ? Theme.subtext : Theme.success
                small: true
                wrapMode: Text.Wrap
                elide: Text.ElideNone
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: Status.wifi !== null && Status.wifi.enabled
            text: "Networks"
            note: Status.scanning ? "Looking…" : (root.others.length + " in range")
        }
        // Nothing in range: say what to do.
        Label {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled && root.others.length === 0 && !Status.scanning
            text: "No other network in range. R looks again."
            small: true
            color: Theme.muted
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 6 * 40
            visible: Status.wifi !== null && Status.wifi.enabled
            spacing: 0
            Repeater {
                id: rows
                model: root.others
                WifiRow {
                    required property var modelData
                    required property int index
                    width: parent ? parent.width : 0
                    net: modelData
                    number: index + 1
                    onAsked: ssid => root.asked = ssid
                    onActiveFocusChanged: if (activeFocus)
                        root.chosen = modelData.ssid
                }
            }
            PanelRow {
                width: parent ? parent.width : 0
                icon: "plus"
                title: "Hidden network"
                onActivated: {
                    root.hidden = true;
                    Ui.wifiTarget = "";
                    ssidField.input.forceActiveFocus();
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi !== null && !Status.wifi.enabled
            text: "Wi-Fi is off. Space turns it on."
            color: Theme.subtext
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi === null
            text: "No Wi-Fi device found."
            color: Theme.subtext
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: root.hints
        }
    }
}
