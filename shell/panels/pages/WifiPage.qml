import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../../services/Quality.js" as Quality
import "../../services/WifiRows.js" as WifiRows
import "../../services/Traffic.js" as Traffic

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
// ADR 0289: only what a person needs, and alive. The network in use,
// large, with the switch beside it and one pill saying how good it is;
// the traffic as two smooth live curves; the tools as tiles; the networks
// with a check on the one in use. No title from the bar, no line of
// numbers, no key hints: the numbers stay for a screen reader and in
// Details, the keys work as before.
// ADR 0297 (Saman, 2026-12-24): calm, as Battery. Under the name the
// verdict in plain words; then four readings in one row of equal tiles
// (signal, delay, down, up); the tools as one-line buttons; the list
// without the network in use, which Details forgets.
FocusScope {
    id: root
    property Item first: Ui.wifiTarget !== "" ? (hidden ? ssidField.input : (Ui.wifiEnterprise ? userField.input : passField.input)) : radio
    // The open tile's drawer: "", "share", "dns" or "details" (ADR 0211).
    property string drawer: ""
    readonly property bool showDetails: drawer === "details"
    readonly property bool showQr: drawer === "share"
    property string eap: "peap"
    property bool hidden: false
    property bool customDns: false
    // ADR 0294: the panel opens on what is known (the list read before, the
    // network in use live from NetworkManager) and looks again behind it.
    Component.onCompleted: {
        Status.scan(true);
        Net.watching = true;
    }
    Component.onDestruction: {
        Net.watching = false;
        Ui.wifiTarget = "";
        Ui.wifiEnterprise = false;
    }
    readonly property var nets: WifiRows.withLive(Status.networks, Status.liveWifi)
    readonly property var activeNet: root.nets.find(n => n.active) || null
    // The network in use, then the other saved ones, then the rest, each
    // by strength (ADR 0211). The one in use is a row so it can be forgotten.
    readonly property var listed: WifiRows.rows(root.nets)
    // ADR 0297: the network in use is the answer above, not a row again;
    // hovering it shows the ✕ that forgets it.
    readonly property var others: root.listed.filter(n => !n.active)
    readonly property int savedCount: root.others.filter(n => WifiRows.saved(n)).length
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
        } else if (event.key === Qt.Key_S && !root.typing && root.activeNet !== null) {
            Net.runSpeed();
            event.accepted = true;
        } else if (event.key === Qt.Key_Q && !root.typing && root.activeNet !== null && Net.qrAvailable) {
            root.toggleDrawer("share");
            shareRow.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_D && !root.typing && root.activeNet !== null) {
            root.drawer = "dns";
            dns.forceActiveFocus();
            event.accepted = true;
        } else if (event.key === Qt.Key_I && !root.typing && root.activeNet !== null) {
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
        } else if (event.key === Qt.Key_Delete && !root.typing && summary.canForget) {
            // ADR 0297: the network in use has no row; Delete twice
            // forgets it, as a row's Delete.
            if (summary.armed)
                summary.forget();
            else {
                summary.armed = true;
                armTimer.restart();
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

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        // The title only when there is a way back (ADR 0286).
        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: showBack
            title: "Wi-Fi"
            onBack: Ui.back()
        }

        // The answer first: the network in use, and in words how good it is.
        Item {
            id: summary
            Layout.fillWidth: true
            visible: Status.wifi !== null
            implicitHeight: sumName.y + sumName.implicitHeight + (verdict.visible ? verdict.height + 8 : 0) + (sumLine.visible ? sumLine.implicitHeight + 4 : 0) + 2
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
            // ADR 0297 (Saman, 2026-12-24): pointing at the network in use
            // shows a ✕ before the switch; a click forgets it. From the
            // keys, Delete shows it red and a second Delete forgets it.
            HoverHandler {
                id: summaryHover
            }
            property bool armed: false
            readonly property bool canForget: root.activeNet !== null && WifiRows.saved(root.activeNet)
            function forget() {
                summary.armed = false;
                Status.forget(root.activeNet.ssid);
            }
            Timer {
                id: armTimer
                interval: 3000
                onTriggered: summary.armed = false
            }
            IconButton {
                id: forgetX
                anchors.right: radio.left
                anchors.rightMargin: 8
                anchors.verticalCenter: sumName.verticalCenter
                visible: summary.canForget && (summaryHover.hovered || summary.armed)
                name: "x"
                label: summary.armed ? "Delete again to forget " + root.activeNet.ssid : "Forget " + (root.activeNet ? root.activeNet.ssid : "")
                radius: width / 2
                // Saman (2026-12-24): a round ✕, its circle always shown.
                implicitWidth: 26
                implicitHeight: 26
                size: 13
                color: summary.armed ? Qt.alpha(Theme.danger, 0.22) : Qt.alpha(Theme.text, 0.10)
                onClicked: summary.forget()
            }
            // The switch beside the network (Space).
            Toggle {
                id: radio
                anchors.right: parent.right
                anchors.verticalCenter: sumName.verticalCenter
                label: "Wi-Fi"
                on: Status.wifi !== null && Status.wifi.enabled
                onToggled: Status.setWifi(!on)
            }
            // ADR 0295: the panel opens on its own icon, large: the bar's
            // fan, lit to the signal of the network in use; struck through
            // with none.
            WifiIcon {
                id: glyph
                anchors.left: parent.left
                anchors.top: parent.top
                size: 44
                // #349 review: the same live state as the bar's icon.
                readonly property bool none: Status.wifi === null || !Status.wifi.enabled || !Status.wifi.ssid
                off: none
                level: none ? 0 : Status.wifiLevel
                color: none ? Theme.subtext : Theme.text
            }
            Label {
                id: sumName
                anchors.left: glyph.right
                anchors.leftMargin: 12
                anchors.verticalCenter: glyph.verticalCenter
                anchors.right: forgetX.visible ? forgetX.left : radio.left
                anchors.rightMargin: 12
                elide: Text.ElideRight
                text: Status.wifi !== null && !Status.wifi.enabled ? "Wi-Fi is off" : root.activeNet ? root.activeNet.ssid : "Not connected"
                font.pixelSize: Math.round(26 * Appearance.textScale)
                font.weight: Font.DemiBold
                color: root.activeNet ? Theme.text : Theme.subtext
            }
            // ADR 0297: the verdict in plain words, a dot in its colour, no
            // well; the numbers are the tiles under it.
            Item {
                id: verdict
                anchors.top: sumName.bottom
                anchors.topMargin: 8
                anchors.left: sumName.left
                visible: root.activeNet !== null && Status.wifiError === "" && summary.said === "" && Status.wifiBusy === ""
                width: verdictRow.implicitWidth
                height: 20
                Accessible.role: Accessible.StaticText
                Accessible.name: root.quality.word + ". " + root.quality.note
                Row {
                    id: verdictRow
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 7
                    Rectangle {
                        width: 7
                        height: 7
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        color: root.qualityColor
                    }
                    Label {
                        text: root.quality.word
                        small: true
                        strong: true
                        color: root.qualityColor
                    }
                }
            }
            Label {
                id: sumLine
                anchors.top: verdict.visible ? verdict.bottom : sumName.bottom
                anchors.topMargin: verdict.visible ? 4 : 2
                anchors.left: sumName.left
                anchors.right: parent.right
                // Only when there is something to say: a problem, what just
                // happened, a join under way, or that nothing is joined.
                visible: text !== ""
                text: Status.wifi !== null && !Status.wifi.enabled ? "" : Status.wifiError !== "" ? Status.wifiError : summary.said !== "" ? "✓ " + summary.said : Status.wifiBusy !== "" ? "Connecting to " + Status.wifiBusy + "…" : !root.activeNet ? "Pick a network" : ""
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

        // ADR 0297 (Saman, 2026-12-24): the line at a glance, four readings
        // in one row of equal tiles, as Battery's (ADR 0296): how strong
        // the signal is, the delay to the internet, and the live rates.
        Row {
            id: glance
            Layout.fillWidth: true
            Layout.topMargin: 18
            visible: root.activeNet !== null
            spacing: 8
            readonly property var p: Net.internetPing
            readonly property var items: [["wifi", (root.activeNet && root.activeNet.signal !== undefined ? root.activeNet.signal : 0) + "%", "Signal"], ["clock", p && p.avg_ms !== null && p.avg_ms !== undefined ? Math.round(p.avg_ms) + " ms" : "…", "Delay"], ["arrow-down", Net.rate(Net.down), "Down"], ["arrow-up", Net.rate(Net.up), "Up"]]
            Repeater {
                model: glance.items
                Rectangle {
                    required property var modelData
                    width: (glance.width - glance.spacing * (glance.items.length - 1)) / glance.items.length
                    height: 76
                    radius: Theme.radiusSmall
                    color: Qt.alpha(Theme.raised, 0.55)
                    border.width: 1
                    border.color: Qt.alpha(Theme.border, 0.7)
                    Column {
                        anchors.centerIn: parent
                        spacing: 3
                        Icon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            name: modelData[0]
                            size: 15
                            color: Theme.muted
                        }
                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: modelData[1]
                            font.pixelSize: Math.round(15 * Appearance.textScale)
                            font.weight: Font.DemiBold
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.text
                        }
                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: modelData[2]
                            small: true
                            color: Theme.muted
                        }
                    }
                }
            }
        }

        // ADR 0290: a hairline between the panel's parts.
        Hairline {
            Layout.topMargin: 16
            Layout.bottomMargin: 2
            // ADR 0294: the tools stand from the first frame when connected,
            // not after the link is read.
            visible: root.activeNet !== null
        }
        // The tools, one tile each; Left and Right walk them.
        Row {
            id: toolRow
            Layout.fillWidth: true
            Layout.topMargin: 14
            visible: root.activeNet !== null
            spacing: 8
            readonly property int shown: Net.qrAvailable ? 4 : 3
            readonly property real tileWidth: (width - spacing * (shown - 1)) / shown
            ToolTile {
                id: speedRow
                compact: true
                width: toolRow.tileWidth
                icon: "gauge"
                title: "Speed"
                key: "S"
                busy: Net.speedRunning
                // ADR 0294: while it measures, the line's real rate right now.
                value: Net.speedRunning ? Traffic.liveSpeed(Net.down, Net.up) : Net.speedError !== "" ? "Failed" : Net.speed ? Traffic.speedWords(Net.speed.down_mbps, Net.speed.up_mbps) : ""
                valueColor: Net.speedError !== "" ? Theme.danger : Net.speed && !Net.speedRunning ? Theme.text : Theme.subtext
                onActivated: Net.runSpeed()
            }
            ToolTile {
                id: shareRow
                compact: true
                visible: root.activeNet !== null && Net.qrAvailable
                width: toolRow.tileWidth
                icon: "qr"
                title: "Share"
                key: "Q"
                open: root.showQr
                value: ""
                valueColor: Theme.subtext
                onActivated: root.toggleDrawer("share")
            }
            ToolTile {
                id: dns
                compact: true
                width: toolRow.tileWidth
                icon: "globe"
                title: "DNS"
                key: "D"
                open: root.drawer === "dns"
                // ADR 0294: until the link (and the presets) are read, the
                // tile does not guess.
                value: (Net.link === null && Net.pendingDns === "" && !root.customDns) || root.dnsOptions.findIndex(o => o.id === root.dnsNow) < 0 ? "…" : root.dnsOptions[root.dnsAt].label
                valueColor: Net.dnsError !== "" ? Theme.danger : Net.link === null ? Theme.subtext : root.dnsNow !== "auto" ? Theme.accent : Theme.text
                onActivated: {
                    if (root.customDns)
                        dnsField.input.forceActiveFocus();
                    else
                        root.toggleDrawer("dns");
                }
            }
            ToolTile {
                id: detailsRow
                compact: true
                width: toolRow.tileWidth
                icon: "info"
                title: "Details"
                key: "I"
                open: root.showDetails
                value: ""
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
                    radius: Theme.radiusSmall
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
                model: Net.link && root.showDetails ? [["Address", Net.link.ip ? Net.link.ip : "None"], ["Gateway", Net.link.gateway ? Net.link.gateway + (Net.gatewayPing && Net.gatewayPing.avg_ms !== null ? "  " + Math.round(Net.gatewayPing.avg_ms) + " ms" : "") : "None"], ["DNS server", Net.link.dns.length ? Net.link.dns[0] : "None"], ["Loss", details.p ? Math.round(details.p.loss) + "%" + (details.p.jitter_ms !== null ? "  ±" + Math.round(details.p.jitter_ms) + " ms" : "") : "…"], ["Band", Net.link.band ? Net.link.band + (Net.link.rate_mbps ? "  " + Net.link.rate_mbps + " Mbit/s" : "") : "None"], ["Channel", Net.link.channel ? String(Net.link.channel) : "None"], ["Used", Net.link.rx_bytes !== null ? "↓ " + Net.bytes(Net.link.rx_bytes) + "  ↑ " + Net.bytes(Net.link.tx_bytes) : "None"]] : []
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

        Hairline {
            Layout.topMargin: 14
            Layout.bottomMargin: 2
            visible: Status.wifi !== null && Status.wifi.enabled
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
                model: root.others
                WifiRow {
                    required property var modelData
                    required property int index
                    width: parent ? parent.width : 0
                    net: modelData
                    number: index + 1
                    heading: index === 0 ? (WifiRows.saved(modelData) ? "Saved" : "In range") : index === root.savedCount ? "In range" : ""
                    headingNote: index === 0 && Status.scanning ? "Looking…" : ""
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
            text: "Space turns it on."
            color: Theme.subtext
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi === null
            text: "No Wi-Fi device found."
            color: Theme.subtext
        }
    }
}
