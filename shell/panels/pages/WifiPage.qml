import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Wi-Fi: the radio, every network in range, and the sign-in: a password,
// or for a work or school (802.1X) network a user name, a password, the
// method and the server's domain, all here (ADR 0187: never another tool).
// R rescans. Delete forgets a saved network. Ctrl+H shows the password.
// ADR 0197: the network in use stands on its own at the top: its signal,
// ping and loss, live speed down and up, address, gateway, band, data
// used, and its DNS (from the network, Cloudflare, Google, Quad9, AdGuard
// or your own). S runs a speed test, Q shows a code a phone joins from, D
// goes to DNS. Every other network is a numbered row: 1 to 9 connect.
FocusScope {
    id: root
    property Item first: Ui.wifiTarget !== "" ? (hidden ? ssidField.input : (Ui.wifiEnterprise ? userField.input : passField.input)) : radio
    property string eap: "peap"
    property bool hidden: false
    readonly property int preferredWidth: 480
    property bool showQr: false
    property bool customDns: false
    Component.onCompleted: { Status.scan(true); Net.watching = true; }
    Component.onDestruction: { Net.watching = false; Ui.wifiTarget = ""; Ui.wifiEnterprise = false; }
    readonly property var activeNet: Status.networks.find(n => n.active) || null
    readonly property var others: Status.networks.filter(n => !n.active)
    readonly property bool typing: passField.input.activeFocus || ssidField.input.activeFocus || userField.input.activeFocus || domainField.input.activeFocus || dnsField.input.activeFocus
    implicitHeight: col.implicitHeight

    // A network chosen in the list asks for its password right here.
    Connections {
        target: Ui
        function onWifiTargetChanged() {
            if (Ui.wifiTarget !== "") Qt.callLater(() => (Ui.wifiEnterprise ? userField : passField).input.forceActiveFocus());
        }
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_R && !root.typing) {
            Status.scan(true); event.accepted = true;
        } else if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9 && !root.typing) {
            const row = rows.itemAt(event.key - Qt.Key_1);
            if (row) { row.forceActiveFocus(); row.activated(); }
            event.accepted = true;
        } else if (event.key === Qt.Key_S && !root.typing && Net.link) {
            Net.runSpeed(); event.accepted = true;
        } else if (event.key === Qt.Key_Q && !root.typing && Net.link) {
            root.showQr = !root.showQr;
            if (root.showQr) Net.showQr();
            event.accepted = true;
        } else if (event.key === Qt.Key_D && !root.typing && Net.link) {
            dns.forceActiveFocus(); event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.showQr) {
            root.showQr = false; event.accepted = true;
        } else if (event.key === Qt.Key_Escape && Ui.wifiTarget !== "") {
            cancel(); event.accepted = true;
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
        if (ssid === "") return;
        // An empty field is no password: an open hidden network takes none,
        // and Status.connect pipes any string, even "" (audit UI-11).
        if (Ui.wifiEnterprise) {
            if (userField.text.trim() === "") { userField.input.forceActiveFocus(); return; }
            Status.connect(ssid, passField.text, {
                identity: userField.text.trim(), eap: root.eap, domain: domainField.text.trim()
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

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader {
            Layout.fillWidth: true
            title: "Wi-Fi"
            onBack: Ui.back()
            Item {
                width: 28; height: 28
                Accessible.role: Accessible.Button
                Accessible.name: "Scan for networks"
                Accessible.onPressAction: Status.scan(true)
                Icon { anchors.centerIn: parent; name: "refresh"; size: 18; color: Status.scanning ? Theme.accent : Theme.subtext }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Status.scan(true) }
            }
            Toggle {
                id: radio
                label: "Wi-Fi"
                on: Status.wifi !== null && Status.wifi.enabled
                onToggled: Status.setWifi(!on)
            }
        }

        // The network in use, on its own: who, how well, how fast.
        Rectangle {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            implicitHeight: heroCol.implicitHeight + 28
            color: Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.55)
            border.color: root.activeNet ? Theme.accent : Theme.border
            border.width: Theme.borderWidth
            radius: Theme.radiusControl
            Column {
                id: heroCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 14
                spacing: 14
                Item {
                    width: parent.width
                    height: 44
                    SignalBars {
                        id: heroBars
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        signal: root.activeNet ? root.activeNet.signal : 0
                        barWidth: 5
                        tall: 26
                        spacing: 3
                    }
                    Column {
                        anchors.left: heroBars.right
                        anchors.leftMargin: 14
                        anchors.right: pingBox.left
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 3
                        Label {
                            width: parent.width
                            text: root.activeNet ? root.activeNet.ssid : "Not connected"
                            font.pixelSize: 17
                            strong: true
                            color: root.activeNet ? Theme.text : Theme.subtext
                        }
                        Text {
                            width: parent.width
                            text: !root.activeNet ? "Pick a network: 1 to 9"
                                : [Net.link && Net.link.band, Net.link && Net.link.channel ? "ch " + Net.link.channel : "", Net.link && Net.link.rate_mbps ? Net.link.rate_mbps + " Mbit/s" : "", Format.security(root.activeNet), root.activeNet.signal + "%"].filter(x => x).join("  ·  ")
                            font.family: Theme.fontMono
                            font.pixelSize: 11
                            color: Theme.muted
                            elide: Text.ElideRight
                        }
                    }
                    Column {
                        id: pingBox
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.activeNet !== null
                        spacing: 2
                        Text {
                            anchors.right: parent.right
                            readonly property var p: Net.internetPing
                            text: p && p.avg_ms !== null ? Math.round(p.avg_ms) + " ms" : (p ? "no reply" : "…")
                            font.family: Theme.fontMono
                            font.pixelSize: 20
                            font.weight: Font.Medium
                            color: !p ? Theme.muted : p.avg_ms === null ? Theme.danger : p.avg_ms < 60 ? Theme.accent : Theme.warning
                        }
                        Text {
                            anchors.right: parent.right
                            readonly property var p: Net.internetPing
                            text: p ? ("loss " + Math.round(p.loss) + "%" + (p.jitter_ms !== null ? "  ±" + Math.round(p.jitter_ms) + " ms" : "")) : "ping"
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            color: p && p.loss > 0 ? Theme.warning : Theme.muted
                        }
                    }
                }
                // The code a phone joins from (Q), built only when asked.
                Loader {
                    width: parent.width
                    active: root.showQr
                    visible: active
                    sourceComponent: Item {
                        height: Math.max(qrBox.height, qrNote.implicitHeight)
                        QrCode {
                            id: qrBox
                            anchors.left: parent.left
                            rows: Net.qr ? Net.qr.rows : []
                            module: 4
                            visible: Net.qr !== null
                        }
                        Text {
                            id: qrNote
                            anchors.left: qrBox.visible ? qrBox.right : parent.left
                            anchors.leftMargin: qrBox.visible ? 16 : 0
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            wrapMode: Text.Wrap
                            text: Net.qrError !== "" ? Net.qrError : Net.qr ? "Point a phone's camera here to join " + Net.qr.ssid + ". Q or Esc hides it." : "Making the code…"
                            font.family: Theme.font
                            font.pixelSize: 12
                            color: Net.qrError !== "" ? Theme.danger : Theme.subtext
                        }
                    }
                }
                // Live speed.
                Row {
                    width: parent.width
                    spacing: 16
                    visible: root.activeNet !== null && !root.showQr
                    Spark { width: (parent.width - 16) / 2; label: "DOWN"; value: Net.rate(Net.down); history: Net.downHistory; color: Theme.accent }
                    Spark { width: (parent.width - 16) / 2; label: "UP"; value: Net.rate(Net.up); history: Net.upHistory; color: Theme.turquoise }
                }
                // The facts, two columns.
                Grid {
                    width: parent.width
                    columns: 2
                    columnSpacing: 16
                    rowSpacing: 6
                    visible: Net.link !== null && !root.showQr
                    Repeater {
                        model: Net.link ? [
                            ["IP", Net.link.ip || "none"],
                            ["Gateway", Net.link.gateway ? Net.link.gateway + (Net.gatewayPing && Net.gatewayPing.avg_ms !== null ? "  " + Math.round(Net.gatewayPing.avg_ms) + " ms" : "") : "none"],
                            ["DNS", Net.link.dns.length ? Net.link.dns[0] : "none"],
                            ["Used", Net.link.rx_bytes !== null ? "↓" + Net.bytes(Net.link.rx_bytes) + " ↑" + Net.bytes(Net.link.tx_bytes) : "none"]
                        ] : []
                        Item {
                            required property var modelData
                            width: (heroCol.width - 16) / 2
                            height: 16
                            Text {
                                anchors.left: parent.left
                                text: modelData[0]
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                                color: Theme.muted
                            }
                            Text {
                                anchors.right: parent.right
                                width: parent.width - 52
                                horizontalAlignment: Text.AlignRight
                                elide: Text.ElideLeft
                                text: modelData[1]
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                                color: Theme.text
                            }
                        }
                    }
                }
            }
        }

        // DNS: from the network, a preset, or your own (D).
        SectionTitle {
            Layout.fillWidth: true
            visible: Net.link !== null
            text: "DNS"
            note: Net.dnsError !== "" ? Net.dnsError : (Net.link && Net.link.dns_mode === "auto" ? "From the network" : "Yours, for this network")
        }
        Segmented {
            id: dns
            Layout.fillWidth: true
            visible: Net.link !== null
            label: "DNS servers"
            options: [{ id: "auto", label: "Auto" }].concat(Net.presets.map(p => ({ id: p.id, label: p.name }))).concat([{ id: "custom", label: "Own" }])
            current: root.customDns ? "custom" : Net.pendingDns !== "" ? (Net.pendingDns.indexOf(".") >= 0 || Net.pendingDns.indexOf(":") >= 0 ? "custom" : Net.pendingDns) : (Net.link ? Net.link.dns_mode : "auto")
            onChosen: id => {
                if (id === "custom") { root.customDns = true; dnsField.input.forceActiveFocus(); }
                else { root.customDns = false; Net.setDns(id); }
            }
        }
        Field {
            id: dnsField
            Layout.fillWidth: true
            visible: root.customDns || (Net.link !== null && Net.link.dns_mode === "custom")
            placeholder: "Servers, e.g. 10.0.0.53, 9.9.9.9"
            onAccepted: { if (text.trim() !== "") { Net.setDns(text.trim()); root.customDns = false; dns.forceActiveFocus(); } }
        }

        // Speed test (S).
        Item {
            Layout.fillWidth: true
            visible: Net.link !== null
            implicitHeight: 34
            Text {
                id: speedLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "SPEED TEST"
                font.family: Theme.fontMono
                font.pixelSize: 10
                font.letterSpacing: 1
                color: Theme.muted
            }
            Text {
                anchors.left: speedLabel.right
                anchors.leftMargin: 14
                anchors.right: speedKey.left
                anchors.rightMargin: 10
                anchors.verticalCenter: parent.verticalCenter
                elide: Text.ElideRight
                text: Net.speedRunning ? "Measuring…" : Net.speedError !== "" ? Net.speedError
                    : Net.speed ? "↓ " + Net.speed.down_mbps + "   ↑ " + Net.speed.up_mbps + " Mbit/s" : "Through Cloudflare, about 15 s"
                font.family: Theme.fontMono
                font.pixelSize: Net.speed && !Net.speedRunning ? 14 : 11
                font.weight: Net.speed && !Net.speedRunning ? Font.Medium : Font.Normal
                color: Net.speedError !== "" ? Theme.danger : Net.speed && !Net.speedRunning ? Theme.text : Theme.subtext
            }
            KeyChord {
                id: speedKey
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                keys: ["S"]
                quiet: true
            }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Net.runSpeed() }
        }

        // Password prompt
        Rectangle {
            Layout.fillWidth: true
            visible: Ui.wifiTarget !== "" || root.hidden
            implicitHeight: prompt.implicitHeight + 24
            radius: Theme.radiusControl
            color: Theme.accentSoft
            ColumnLayout {
                id: prompt
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 12
                spacing: 8
                Label {
                    Layout.fillWidth: true
                    text: root.hidden ? "Connect to a hidden network"
                        : (Ui.wifiEnterprise ? ("Sign in to " + Ui.wifiTarget) : ("Password for " + Ui.wifiTarget))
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
                    options: [{ id: "peap", label: "PEAP" }, { id: "ttls", label: "TTLS" }]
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
                    text: domainField.text.trim() === ""
                        ? "Without the server's domain its certificate is not checked."
                        : "The server must prove it is " + domainField.text.trim() + "."
                    color: domainField.text.trim() === "" ? Theme.subtext : Theme.success
                    small: true
                    wrapMode: Text.Wrap
                    elide: Text.ElideNone
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Item { Layout.fillWidth: true }
                    Button { text: "Cancel"; onClicked: root.cancel() }
                    Button { text: "Connect"; primary: true; onClicked: root.submit() }
                }
            }
        }

        Label {
            Layout.fillWidth: true
            visible: Status.wifiError !== ""
            text: Status.wifiError
            color: Theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            text: "Networks"
            note: Status.scanning ? "Scanning…" : (root.others.length + " in range")
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 330
            visible: Status.wifi !== null && Status.wifi.enabled
            Repeater {
                id: rows
                model: root.others
                WifiRow {
                    required property int index
                    width: parent ? parent.width : 0
                    number: index + 1
                }
            }
            ListRow {
                width: parent ? parent.width : 0
                title: "Hidden network…"
                leading: Component { Icon { name: "plus"; color: Theme.subtext } }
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
            color: Theme.muted
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi === null
            text: "No Wi-Fi device found."
            color: Theme.muted
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["1–9", "Connect"], ["S", "Speed"], ["Q", "Share"], ["D", "DNS"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
