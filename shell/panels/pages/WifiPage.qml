import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../../services/Quality.js" as Quality
import "../../services/WifiRows.js" as WifiRows

// Wi-Fi (ADR 0197, 0204, 0211), calm and whole (ADR 0200). The answer
// first: the network in use, large, and in words how good it is ("Excellent:
// ready for calls and games") before the numbers. Under it one live graph,
// down and up. Then four tiles, one per tool: Speed (S), Share (Q, a code a
// phone joins from), DNS (D) and Details (I); a tile opens its drawer right
// under the row, one at a time. Then the networks, Saved first (the one in
// use at the top), then In range: 1 to 9 connect from anywhere, Enter
// connects, Delete twice forgets a saved one, the one in use too. A
// password or a work or school sign-in (ADR 0187) is asked right here. R
// looks again. Ctrl+H shows a password.
FocusScope {
    id: root
    property Item first: Ui.wifiTarget !== "" ? (hidden ? ssidField.input : (Ui.wifiEnterprise ? userField.input : passField.input)) : radio
    // The open tile's drawer: "", "share", "dns" or "details" (ADR 0211).
    property string drawer: ""
    readonly property bool showDetails: drawer === "details"
    readonly property bool showQr: drawer === "share"
    property string eap: "peap"
    property bool hidden: false
    readonly property int preferredWidth: 480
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
    // The network in use, then the other saved ones, then the rest, each
    // by strength (ADR 0211). The one in use is a row so it can be forgotten.
    readonly property var listed: WifiRows.rows(Status.networks)
    readonly property int savedCount: root.listed.filter(n => WifiRows.saved(n)).length
    readonly property var quality: Quality.verdict(Net.internetPing, root.activeNet ? root.activeNet.signal : undefined)
    readonly property color qualityColor: ({
            great: Theme.success,
            good: Theme.accent,
            poor: Theme.warning,
            bad: Theme.danger,
            wait: Theme.muted
        })[root.quality.level]
    function toggleDrawer(which) {
        root.drawer = root.drawer === which ? "" : which;
        if (root.drawer === "share")
            Net.showQr();
    }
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
            root.toggleDrawer("share");
            shareRow.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_D && !root.typing && Net.link) {
            root.drawer = "dns";
            dns.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_I && !root.typing && Net.link) {
            root.toggleDrawer("details");
            detailsRow.forceActiveFocus();
            event.accepted = true;
        } else if ((event.key === Qt.Key_Left || event.key === Qt.Key_Right) && !root.typing && root.tiles.indexOf(root.Window.activeFocusItem) >= 0) {
            // Left and Right walk the tiles; on DNS with its drawer open
            // they step through the choices instead.
            const f = root.Window.activeFocusItem;
            const by = event.key === Qt.Key_Right ? 1 : -1;
            if (f === dns && root.drawer === "dns")
                root.stepDns(by);
            else {
                const vis = root.tiles.filter(t => t.visible);
                const next = vis[vis.indexOf(f) + by];
                if (next)
                    next.forceActiveFocus();
            }
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.drawer !== "") {
            root.drawer = "";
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
    readonly property var tiles: [speedRow, shareRow, dns, detailsRow]
    function stepDns(by) {
        const o = root.dnsOptions[root.dnsAt + by];
        if (!o || by === 0)
            return;
        if (o.id === "custom") {
            root.customDns = true;
            Qt.callLater(() => dnsField.input.forceActiveFocus());
        } else {
            root.customDns = false;
            Net.setDns(o.id);
        }
    }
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
            h.push(root.drawer === "dns" ? ["←→", "Change"] : ["Enter", "Choose"]);
        else if (radio.activeFocus)
            h.push(["Space", Status.wifi && Status.wifi.enabled ? "Turn off" : "Turn on"]);
        if (root.tiles.indexOf(f) >= 0 && !(f === dns && root.drawer === "dns"))
            h.push(["←→", "Tools"]);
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

        // The answer first: the network in use, and in words how good it is.
        Item {
            id: summary
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            implicitHeight: sumName.implicitHeight + (verdict.visible ? verdict.implicitHeight + 4 : 0) + sumLine.implicitHeight + 4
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
            // The verdict: a coloured square, a word, what it means.
            Row {
                id: verdict
                anchors.top: sumName.bottom
                anchors.topMargin: 4
                anchors.left: parent.left
                spacing: 8
                visible: root.activeNet !== null && Status.wifiError === "" && summary.said === "" && Status.wifiBusy === ""
                Accessible.role: Accessible.StaticText
                Accessible.name: root.quality.word + ". " + root.quality.note
                Rectangle {
                    width: 8
                    height: 8
                    anchors.verticalCenter: parent.verticalCenter
                    color: root.qualityColor
                }
                Label {
                    text: root.quality.word
                    strong: true
                    color: root.qualityColor
                }
                Label {
                    visible: root.quality.note !== ""
                    text: root.quality.note
                    color: Theme.subtext
                }
            }
            Label {
                id: sumLine
                anchors.top: verdict.visible ? verdict.bottom : sumName.bottom
                anchors.topMargin: verdict.visible ? 4 : 2
                anchors.left: parent.left
                anchors.right: parent.right
                readonly property var p: Net.internetPing
                text: Status.wifiError !== "" ? Status.wifiError : summary.said !== "" ? "✓ " + summary.said : Status.wifiBusy !== "" ? "Connecting to " + Status.wifiBusy + "…" : !root.activeNet ? "Pick a network: 1 to 9" : [p && p.avg_ms !== null ? Math.round(p.avg_ms) + " ms" : "", Net.link && Net.link.band ? Net.link.band : "", Net.link && Net.link.rate_mbps ? Net.link.rate_mbps + " Mbit/s" : "", Format.security(root.activeNet)].filter(x => x).join(" · ")
                small: true
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                color: Status.wifiError !== "" ? Theme.danger : summary.said !== "" ? Theme.success : Theme.muted
            }
            // Busy: the same running line every row uses.
            Feel {
                busy: Status.wifiBusy !== ""
                anchors.bottomMargin: -6
            }
        }

        // Live traffic, down and up, as one picture.
        FlowGraph {
            Layout.fillWidth: true
            Layout.topMargin: 12
            Layout.bottomMargin: 8
            visible: root.activeNet !== null && Status.wifi !== null && Status.wifi.enabled
            down: Net.downHistory
            up: Net.upHistory
            downText: Net.rate(Net.down)
            upText: Net.rate(Net.up)
        }

        // The tools, one tile each; Left and Right walk them.
        Row {
            id: toolRow
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: Net.link !== null
            spacing: 8
            readonly property int shown: Net.qrAvailable ? 4 : 3
            readonly property real tileWidth: (width - spacing * (shown - 1)) / shown
            ToolTile {
                id: speedRow
                width: toolRow.tileWidth
                icon: "gauge"
                title: "Speed"
                key: "S"
                busy: Net.speedRunning
                value: Net.speedRunning ? "Measuring…" : Net.speedError !== "" ? "Failed" : Net.speed ? "↓" + Math.round(Net.speed.down_mbps) + " ↑" + Math.round(Net.speed.up_mbps) : "Measure"
                valueColor: Net.speedError !== "" ? Theme.danger : Net.speed && !Net.speedRunning ? Theme.text : Theme.subtext
                onActivated: Net.runSpeed()
            }
            ToolTile {
                id: shareRow
                visible: Net.link !== null && Net.qrAvailable
                width: toolRow.tileWidth
                icon: "qr"
                title: "Share"
                key: "Q"
                open: root.showQr
                value: root.showQr ? "Hide code" : "Show code"
                valueColor: Theme.subtext
                onActivated: root.toggleDrawer("share")
            }
            ToolTile {
                id: dns
                width: toolRow.tileWidth
                icon: "globe"
                title: "DNS"
                key: "D"
                open: root.drawer === "dns"
                value: root.dnsOptions[root.dnsAt] ? root.dnsOptions[root.dnsAt].label : ""
                valueColor: Net.dnsError !== "" ? Theme.danger : root.dnsNow !== "auto" ? Theme.accent : Theme.text
                onActivated: {
                    if (root.customDns)
                        dnsField.input.forceActiveFocus();
                    else
                        root.toggleDrawer("dns");
                }
            }
            ToolTile {
                id: detailsRow
                width: toolRow.tileWidth
                icon: "info"
                title: "Details"
                key: "I"
                open: root.showDetails
                value: Net.link && Net.link.ip ? Net.link.ip : "No address"
                onActivated: root.toggleDrawer("details")
            }
        }

        // DNS drawer: the choices as a row of chips; Left and Right on the
        // tile step through them, Net.setDns waits until they stop.
        Flow {
            id: dnsChips
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: root.drawer === "dns" && Net.link !== null
            spacing: 6
            Repeater {
                model: root.dnsOptions
                Rectangle {
                    required property var modelData
                    required property int index
                    readonly property bool on: index === root.dnsAt
                    width: chipText.implicitWidth + 18
                    height: 28
                    radius: Theme.radiusControl
                    color: on ? Theme.accent : chipHover.hovered ? Theme.raised : "transparent"
                    border.color: on ? Theme.accent : Theme.border
                    border.width: Theme.borderWidth
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.label
                    Accessible.checked: on
                    HoverHandler {
                        id: chipHover
                    }
                    Label {
                        id: chipText
                        anchors.centerIn: parent
                        // Short on a chip, so all fit on one line.
                        text: parent.modelData.id === "auto" ? "Auto" : parent.modelData.label
                        small: true
                        strong: parent.on
                        color: parent.on ? Theme.accentInk : Theme.text
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.stepDns(parent.index - root.dnsAt);
                            dns.forceActiveFocus();
                        }
                    }
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: root.drawer === "dns" && Net.dnsError !== ""
            text: Net.dnsError
            small: true
            color: Theme.danger
        }
        Field {
            id: dnsField
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: root.customDns || (root.drawer === "dns" && Net.link !== null && Net.link.dns_mode === "custom")
            placeholder: "Servers, e.g. 10.0.0.53, 9.9.9.9"
            onAccepted: {
                if (text.trim() !== "") {
                    Net.setDns(text.trim());
                    root.customDns = false;
                    dns.forceActiveFocus();
                    summary.say("DNS set");
                }
            }
        }

        // Share drawer: the code (Q), built only when asked.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: root.showQr
            implicitHeight: qrLoader.item ? qrLoader.item.height + 4 : 0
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

        // Details drawer: everything else about the link, as two columns.
        GridLayout {
            id: details
            Layout.fillWidth: true
            Layout.topMargin: 10
            columns: 2
            columnSpacing: 16
            rowSpacing: 8
            visible: root.showDetails && Net.link !== null
            readonly property var p: Net.internetPing
            Repeater {
                model: Net.link && root.showDetails ? [["Address", Net.link.ip ? Net.link.ip : "None"], ["Gateway", Net.link.gateway ? Net.link.gateway + (Net.gatewayPing && Net.gatewayPing.avg_ms !== null ? "  " + Math.round(Net.gatewayPing.avg_ms) + " ms" : "") : "None"], ["DNS server", Net.link.dns.length ? Net.link.dns[0] : "None"], ["Loss", details.p ? Math.round(details.p.loss) + "%" + (details.p.jitter_ms !== null ? "  ±" + Math.round(details.p.jitter_ms) + " ms" : "") : "…"], ["Channel", Net.link.channel ? String(Net.link.channel) : "None"], ["Used", Net.link.rx_bytes !== null ? "↓ " + Net.bytes(Net.link.rx_bytes) + "  ↑ " + Net.bytes(Net.link.tx_bytes) : "None"]] : []
                Column {
                    required property var modelData
                    Layout.fillWidth: true
                    Layout.preferredWidth: 1
                    spacing: 1
                    Label {
                        width: parent.width
                        text: parent.modelData[0]
                        small: true
                        color: Theme.muted
                    }
                    Label {
                        width: parent.width
                        text: parent.modelData[1]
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
            // The rows head their own groups; this says only that none is near.
            visible: Status.wifi !== null && Status.wifi.enabled && root.listed.length === 0
            text: "Networks"
            note: Status.scanning ? "Looking…" : (root.listed.length + " in range")
        }
        // Nothing in range: say what to do.
        Label {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled && root.listed.length === 0 && !Status.scanning
            text: "No network in range. R looks again."
            small: true
            color: Theme.muted
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 6 * 40 + 56
            visible: Status.wifi !== null && Status.wifi.enabled
            spacing: 0
            Repeater {
                id: rows
                model: root.listed
                WifiRow {
                    required property var modelData
                    required property int index
                    width: parent ? parent.width : 0
                    net: modelData
                    number: index + 1
                    heading: index === 0 ? (WifiRows.saved(modelData) ? "Saved" : "In range") : index === root.savedCount ? "In range" : ""
                    headingNote: index === 0 ? (Status.scanning ? "Looking…" : root.listed.length + " near") : ""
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
