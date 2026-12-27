import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Bluetooth
import Quickshell.Services.Pipewire
import qs.services
import qs.components
import "../../services/Bt.js" as Bt

// Bluetooth (ADR 0199, ADR 0212). The answer first: how many are
// connected, and under it the one thing that matters now (a battery
// running out, else where the sound plays). Connected devices are cards,
// two to a row, each with its kind and its battery as ten cells; saved
// devices and devices nearby are quiet rows. Opening the panel looks for
// devices for 30 seconds; devices that only show an address are counted,
// not listed. A device paired here connects right after.
// Enter connects or disconnects (pairs a new device first), T trusts,
// Delete forgets, S looks again, V makes this computer visible to others.
// ADR 0200: every row answers the same way (Feel): busy while BlueZ works,
// the result said on the row for a moment, Delete pressed twice to forget,
// and the keys at the foot are the ones the chosen row takes.
// ADR 0290: only what a person needs. What is connected, large, with the
// switch beside it; each connected device a quiet card with its battery as
// a ring round its icon; saved and nearby devices as plain rows with words
// only for what is happening. No title from the bar, no key hints; the
// keys work as before.
FocusScope {
    id: root
    // The keyboard's first stop: the pairing question while one is asked
    // (its field, else Pair, else Done), else the switch. The panel moves
    // focus here after the page loads, so a question opening the page keeps
    // the keys (ADR 0264).
    property Item first: ask.visible ? ask.target : radio
    implicitHeight: col.implicitHeight

    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property bool on: adapter !== null && adapter.enabled
    readonly property var devices: Bluetooth.devices.values.slice().sort((a, b) => a.name.localeCompare(b.name))
    readonly property var connected: devices.filter(d => d.connected)
    readonly property var paired: devices.filter(d => d.paired && !d.connected)
    readonly property var nearby: devices.filter(d => !d.paired && !d.connected)
    readonly property var found: nearby.filter(d => Bt.named(d.name, d.deviceName))
    readonly property int unnamed: nearby.length - found.length

    // Where the sound plays: the default sink, when it is one of these.
    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker { objects: [root.sink] }
    function plays(d) {
        return root.sink !== null && d !== null && Bt.isSound(root.sink.properties, root.sink.description, d.address, d.name);
    }
    readonly property var soundDevice: connected.find(d => root.plays(d)) ?? null

    // A device moves between groups when it connects or disconnects: the
    // keyboard follows it.
    property string chosen: ""
    readonly property var sel: devices.find(d => d.address === chosen && focusInside()) ?? null

    // What just happened to a device, said on its row for a moment. Kept
    // here, not on the row: the row is made again when it changes group.
    property string flashAddr: ""
    property string flashText: ""
    function flashFor(addr, text) {
        root.flashAddr = addr;
        root.flashText = text;
        flashTimer.restart();
    }
    Timer { id: flashTimer; interval: 1800; onTriggered: root.flashAddr = "" }
    // A device paired from here connects right after: pairing alone leaves
    // it silent, and nobody pairs a device not to use it.
    property string pairing: ""
    // One listener per device, apart from the rows, which come and go.
    Instantiator {
        model: Bluetooth.devices
        delegate: Connections {
            required property var modelData
            target: modelData
            function onConnectedChanged() { root.flashFor(modelData.address, modelData.connected ? "Connected" : "Disconnected"); }
            function onPairedChanged() {
                if (!modelData.paired) return;
                root.flashFor(modelData.address, "Paired");
                // A code shown to type on it has done its work (ADR 0264).
                const q = BtAgent.question;
                if (q && q.show && q.address === modelData.address) BtAgent.dismiss();
                if (root.pairing === modelData.address) { root.pairing = ""; modelData.connect(); }
            }
            // Pairing ended and it is not paired: say so on its row, and
            // what to try (ADR 0264); never a silent stop.
            function onPairingChanged() {
                if (modelData.pairing || modelData.paired || root.pairing !== modelData.address) return;
                root.pairing = "";
                root.flashFor(modelData.address, "Couldn't pair. Put it in pairing mode and try again.");
            }
            function onTrustedChanged() { if (modelData.paired) root.flashFor(modelData.address, modelData.trusted ? "Trusted" : "Not trusted"); }
        }
    }

    // Looking for devices: on opening, for 30 seconds, and again with S.
    readonly property int lookSpan: 30000
    property double lookStarted: 0
    property int lookLeft: 0
    function look() {
        // Never while a pairing question is open (ADR 0264).
        if (!root.on || BtAgent.question !== null) return;
        root.adapter.discovering = true;
        root.lookStarted = Date.now();
        root.lookLeft = Bt.secondsLeft(root.lookStarted, root.lookStarted, root.lookSpan);
        lookTimer.restart();
    }
    function stopLooking() {
        lookTimer.stop();
        root.lookLeft = 0;
        if (root.adapter && root.adapter.discovering) root.adapter.discovering = false;
    }
    Timer {
        id: lookTimer
        interval: 1000
        repeat: true
        onTriggered: {
            root.lookLeft = Bt.secondsLeft(root.lookStarted, Date.now(), root.lookSpan);
            if (root.lookLeft === 0) root.stopLooking();
        }
    }
    Component.onCompleted: root.look()
    onOnChanged: if (root.on) root.look(); else lookTimer.stop()
    Component.onDestruction: if (adapter && adapter.discovering) adapter.discovering = false

    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent) if (p === col) return true;
        return false;
    }

    // When the focused row is made again the keyboard has nowhere to be:
    // it goes back to the chosen device.
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if ((f === null || f === root) && root.chosen !== "") root.refind();
        }
    }
    function refind() {
        Qt.callLater(() => {
            if (root.focusInside()) return;
            for (const r of [inConnected, inPaired, inFound])
                for (let i = 0; i < r.count; i++) {
                    const it = r.itemAt(i);
                    if (it && it.device && it.device.address === root.chosen) { it.forceActiveFocus(); return; }
                }
            root.first.forceActiveFocus();
        });
    }

    Keys.onPressed: event => {
        Ui.key(event);
        if (!root.on) return;
        if (event.key === Qt.Key_S) { if (adapter.discovering) root.stopLooking(); else root.look(); event.accepted = true; }
        else if (event.key === Qt.Key_V) { adapter.discoverable = !adapter.discoverable; event.accepted = true; }
    }

    function word(d) {
        if (d.pairing) return "Pairing…";
        if (d.state === BluetoothDeviceState.Connecting) return "Connecting…";
        if (d.state === BluetoothDeviceState.Disconnecting) return "Disconnecting…";
        if (d.connected) return d.batteryAvailable ? "" : "Connected";
        return "";
    }
    function activate(d) {
        if (d.connected) d.disconnect();
        else if (!d.paired) {
            // Looking for devices while pairing makes many adapters (Intel
            // AX201 among them) time out: stop looking first (ADR 0264).
            root.stopLooking();
            d.trusted = true;
            root.pairing = d.address;
            d.pair();
        }
        else d.connect();
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        // The title only when there is a way back (ADR 0286).
        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: showBack
            title: "Bluetooth"
            onBack: Ui.back()
        }

        Label {
            Layout.fillWidth: true
            visible: root.adapter === null
            text: "No Bluetooth adapter found."
            color: Theme.muted
        }

        // The answer first.
        ColumnLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: 10
            visible: root.adapter !== null
            spacing: 2
            // The headline with the switch beside it (Space).
            Item {
                Layout.fillWidth: true
                implicitHeight: Math.max(headline.implicitHeight, radio.implicitHeight, glyph.height)
                // ADR 0295: the panel opens on its own icon, large: the
                // bar's rune, lit when a device is connected.
                BluetoothIcon {
                    id: glyph
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    size: 44
                    on: root.on
                    connected: root.on && root.connected.length > 0
                    searching: root.on && root.adapter !== null && root.adapter.discovering
                    color: root.on && root.connected.length > 0 ? Theme.text : Theme.subtext
                }
                Label {
                    id: headline
                    anchors.left: glyph.right
                    anchors.leftMargin: 12
                    anchors.right: radio.left
                    anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    text: Bt.headline(root.on, root.connected.length)
                    font.pixelSize: Math.round(26 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    font.features: { "tnum": 1 }
                    color: root.on && root.connected.length > 0 ? Theme.text : Theme.subtext
                }
                Toggle {
                    id: radio
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    label: "Bluetooth"
                    on: root.on
                    onToggled: if (root.adapter) root.adapter.enabled = !root.adapter.enabled
                }
            }
            Label {
                Layout.fillWidth: true
                Layout.leftMargin: 56
                visible: root.on && root.adapter.discoverable
                text: "Others can find “" + (root.adapter ? root.adapter.name : "") + "”"
                small: true
                color: Theme.accent
            }
        }

        // A pairing question from BlueZ (ADR 0264): the code a phone shows,
        // or a PIN or code to type, or a code to type on the device. Enter
        // pairs, Esc declines; nothing pairs without the person's yes.
        Rectangle {
            id: ask
            Layout.fillWidth: true
            radius: Theme.radiusSmall
            color: "transparent"
            border.color: Theme.accent
            border.width: 2
            Layout.bottomMargin: 10
            visible: BtAgent.question !== null
            readonly property var q: BtAgent.question
            implicitHeight: askCol.implicitHeight + 32
            // A question stops the looking (a pairing times out beside it on
            // many adapters) and takes the keyboard.
            // Where the keys go for this question: the field to type in,
            // else Pair (or Allow), else Done for a code only shown.
            readonly property Item target: Bt.asksText(q) ? typed.input : q && q.show ? cancelButton : pairButton
            onQChanged: if (q !== null) {
                root.stopLooking();
                Qt.callLater(() => ask.target.forceActiveFocus());
            }
            function yes() {
                if (!q) return;
                if (q.show) { BtAgent.dismiss(); return; }
                if (Bt.asksText(q) && !Bt.typedOk(q, typed.text)) return;
                // Read before answering: the answer takes the question away.
                if (q.address) root.pairing = q.address;
                BtAgent.answer(true, Bt.asksText(q) ? typed.text : undefined);
                typed.text = "";
            }
            function no() {
                if (!q) return;
                if (q.show) BtAgent.dismiss(); else BtAgent.answer(false);
                typed.text = "";
            }
            Keys.onPressed: event => {
                Ui.key(event);
                if (event.key === Qt.Key_Escape) { ask.no(); event.accepted = true; }
                else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { ask.yes(); event.accepted = true; }
            }
            ColumnLayout {
                id: askCol
                anchors.fill: parent
                anchors.margins: 16
                spacing: 8
                Label {
                    Layout.fillWidth: true
                    text: Bt.askTitle(ask.q)
                    strong: true
                    elide: Text.ElideRight
                }
                Label {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: ask.q ? Bt.spacedCode(ask.q.passkey || ask.q.pin || "") : ""
                    font.family: Theme.font
                    font.pixelSize: Math.round(30 * Appearance.textScale)
                    font.features: { "tnum": 1 }
                    color: Theme.accent
                }
                Label {
                    Layout.fillWidth: true
                    text: Bt.askNote(ask.q)
                    small: true
                    wrapMode: Text.WordWrap
                    color: Theme.muted
                }
                Field {
                    id: typed
                    Layout.fillWidth: true
                    visible: Bt.asksText(ask.q)
                    placeholder: ask.q && ask.q.ask === "passkey" ? "6-digit code" : "PIN"
                    forwardKeys: [ask]
                }
                RowLayout {
                    spacing: 8
                    Button {
                        id: pairButton
                        visible: !(ask.q && ask.q.show)
                        primary: true
                        text: ask.q && (ask.q.ask === "service") ? "Allow" : "Pair"
                        onClicked: ask.yes()
                        Keys.onEscapePressed: ask.no()
                    }
                    Button {
                        id: cancelButton
                        text: ask.q && ask.q.show ? "Done" : "Cancel"
                        onClicked: ask.no()
                        Keys.onEscapePressed: ask.no()
                    }
                }
            }
        }

        Hairline {
            Layout.topMargin: 0
            Layout.bottomMargin: 8
            visible: root.on && root.connected.length > 0
        }
        // Connected: one card each.
        GridLayout {
            Layout.fillWidth: true
            visible: root.on && root.connected.length > 0
            columns: 1
            columnSpacing: 8
            rowSpacing: 8
            Repeater {
                id: inConnected
                model: root.on ? root.connected : []
                DeviceCard {
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true
                    device: modelData
                }
            }
        }

        Hairline {
            visible: root.on && root.paired.length > 0
        }
        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: root.on && root.paired.length > 0
            text: "Saved"
        }
        Repeater {
            id: inPaired
            model: root.on ? root.paired : []
            DeviceRow {
                required property var modelData
                Layout.fillWidth: true
                device: modelData
            }
        }

        Hairline {
            visible: root.on
        }
        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: root.on
            text: "Nearby"
            note: root.adapter && root.adapter.discovering ? "Looking…" : ""
        }
        // Nothing nearby yet: say what to do, not just that it is empty.
        Label {
            Layout.fillWidth: true
            visible: root.on && root.found.length === 0
            text: root.adapter && root.adapter.discovering ? "Put the device in pairing mode; it shows here." : "Press S to look for devices."
            small: true
            color: Theme.muted
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 200
            visible: root.on && root.found.length > 0
            Repeater {
                id: inFound
                model: root.on ? root.found : []
                DeviceRow {
                    required property var modelData
                    width: parent ? parent.width : 0
                    device: modelData
                }
            }
        }
        Label {
            Layout.fillWidth: true
            Layout.leftMargin: 26
            visible: root.on && root.unnamed > 0
            text: Bt.unnamedNote(root.unnamed)
            small: true
            color: Theme.muted
        }
    }

    // What every device takes from the keyboard, card or row.
    component DeviceKeys: FocusScope {
        id: k
        property var device
        property bool armed: false
        readonly property bool selected: activeFocus
        readonly property bool busy: device && (device.pairing || device.state === BluetoothDeviceState.Connecting || device.state === BluetoothDeviceState.Disconnecting)
        readonly property bool flashing: device && root.flashAddr === device.address
        // Forget waits for a second Delete within three seconds.
        Timer { id: disarm; interval: 3000; onTriggered: k.armed = false }
        activeFocusOnTab: true
        onActiveFocusChanged: {
            if (activeFocus && device) root.chosen = device.address;
            else armed = false;
        }
        Accessible.role: Accessible.Button
        Accessible.name: device ? device.name : ""
        Accessible.description: device ? (root.word(device) + (device.connected && device.batteryAvailable ? " battery " + Bt.percent(device.battery) + "%" : "")) : ""
        Keys.onPressed: event => {
            Ui.key(event);
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activate(device); event.accepted = true; }
            else if (event.key === Qt.Key_T && device.paired) { device.trusted = !device.trusted; event.accepted = true; }
            else if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && device.paired) {
                if (k.armed) { k.armed = false; device.forget(); }
                else { k.armed = true; disarm.restart(); }
                event.accepted = true;
            }
            else if (event.key === Qt.Key_Escape && k.armed) { k.armed = false; event.accepted = true; }
            else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                // Between cards, Left and Right walk; on a row they do nothing.
                if (device.connected) {
                    const next = k.nextItemInFocusChain(event.key === Qt.Key_Right);
                    if (next && next.device && next.device.connected) next.forceActiveFocus();
                }
                event.accepted = true;
            }
        }
        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: { k.forceActiveFocus(); root.activate(k.device); }
        }
    }

    // A connected device (ADR 0290): its icon in a ring that is its
    // battery, its name, what it is or that the sound plays on it, and the
    // percent. A quiet well with a hairline, as the panels' pills.
    component DeviceCard: DeviceKeys {
        id: card
        readonly property bool battery: device && device.batteryAvailable
        readonly property bool lowBattery: battery && Bt.low(device.battery)
        readonly property bool sound: root.plays(device)
        readonly property color ringColor: card.lowBattery ? Theme.warning : Theme.accent
        implicitHeight: 64
        // Review of #344: the well sits under Feel (z -1), so the running
        // line still shows while BlueZ works on a chosen card.
        Rectangle {
            z: -2
            anchors.fill: parent
            radius: Theme.radiusInner
            color: card.selected && Ui.keysShown ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover) : Qt.alpha(Theme.raised, 0.75)
            border.color: card.armed ? Theme.danger : card.selected ? Theme.accent : Qt.alpha(Theme.border, 0.9)
            border.width: card.selected || card.armed ? 1.5 : 1
            Behavior on color { ColorAnimation { duration: Theme.motion } }
        }
        Feel { selected: false; busy: card.busy; armed: false; anchors.leftMargin: 0; anchors.rightMargin: 0 }
        // The ring: a faint track, the battery's share in the accent (amber
        // when low); a whole faint ring when the device reports none.
        Canvas {
            id: ring
            anchors.left: parent.left
            anchors.leftMargin: 12
            anchors.verticalCenter: parent.verticalCenter
            width: 42
            height: 42
            property real share: card.battery ? Math.max(0, Math.min(1, Bt.percent(card.device.battery) / 100)) : 0
            property color col: card.ringColor
            onShareChanged: requestPaint()
            onColChanged: requestPaint()
            onPaint: {
                const c = getContext("2d");
                c.reset();
                const r = width / 2 - 2.5, cx = width / 2, cy = height / 2;
                c.lineWidth = 3;
                c.lineCap = "round";
                c.strokeStyle = Qt.alpha(Theme.border, 0.9);
                c.beginPath();
                c.arc(cx, cy, r, 0, Math.PI * 2);
                c.stroke();
                if (share > 0) {
                    c.strokeStyle = col;
                    c.beginPath();
                    c.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * share);
                    c.stroke();
                }
            }
        }
        Icon {
            anchors.centerIn: ring
            name: card.device ? Bt.kindOf(card.device.icon) : "bluetooth"
            size: 18
            color: card.selected ? Theme.accent : Theme.text
        }
        Column {
            anchors.left: ring.right
            anchors.leftMargin: 12
            anchors.right: pct.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 2
            Label {
                width: parent.width
                elide: Text.ElideRight
                text: card.device ? card.device.name : ""
                strong: true
            }
            Label {
                width: parent.width
                elide: Text.ElideRight
                text: card.armed ? "Delete again to forget" : card.flashing ? "✓ " + root.flashText : !card.device ? "" : root.word(card.device) !== "" && root.word(card.device) !== "Connected" ? root.word(card.device) : Bt.kindWord(Bt.kindOf(card.device.icon)) + (card.sound ? " · Sound plays here" : "")
                small: true
                color: card.armed ? Theme.danger : card.flashing ? Theme.success : card.sound ? Theme.accent : Theme.muted
            }
        }
        Row {
            id: pct
            anchors.right: parent.right
            anchors.rightMargin: 14
            anchors.verticalCenter: parent.verticalCenter
            visible: card.battery
            spacing: 1
            Label {
                id: pnum
                text: card.device && card.battery ? Bt.percent(card.device.battery) : ""
                font.pixelSize: Math.round(20 * Appearance.textScale)
                font.weight: Font.DemiBold
                font.features: { "tnum": 1 }
                color: card.lowBattery ? Theme.warning : Theme.text
            }
            Label {
                anchors.baseline: pnum.baseline
                text: "%"
                small: true
                strong: true
                color: card.lowBattery ? Theme.warning : Theme.accent
            }
        }
    }

    // A saved or nearby device: its kind, its name, one quiet word.
    component DeviceRow: DeviceKeys {
        id: row
        Feel { selected: row.selected; busy: row.busy; armed: row.armed }
        implicitHeight: 40
        Icon {
            id: ic
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            name: row.device ? Bt.kindOf(row.device.icon) : "bluetooth"
            size: 16
            color: row.selected ? Theme.accent : Theme.subtext
        }
        Label {
            id: nm
            anchors.left: ic.right
            anchors.leftMargin: 10
            anchors.right: tail.left
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideRight
            text: row.device ? row.device.name : ""
            color: row.selected ? Theme.text : Theme.subtext
        }
        Label {
            id: tail
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: row.armed ? "Delete again to forget"
                : row.flashing ? "✓ " + root.flashText
                : row.device ? root.word(row.device) : ""
            small: true
            color: row.armed ? Theme.danger : row.flashing ? Theme.success : row.selected ? Theme.accent : Theme.muted
        }
    }
}
