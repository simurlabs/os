import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Bluetooth
import qs.services
import qs.components

// Bluetooth (ADR 0199), plain: what is connected with its battery, what is
// paired, what is nearby. One row per device, its name and one quiet word;
// a connected device with a battery shows it as a clear bar.
// Enter connects or disconnects (pairs a new device first), T trusts,
// Delete forgets, S scans, V makes this computer visible to others.
// ADR 0200: every row answers the same way (Feel): busy while BlueZ works,
// the result said on the row for a moment, Delete pressed twice to forget,
// and the keys at the foot are the ones the chosen row takes.
FocusScope {
    id: root
    property Item first: radio
    implicitHeight: col.implicitHeight

    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property bool on: adapter !== null && adapter.enabled
    readonly property var devices: Bluetooth.devices.values.slice().sort((a, b) => a.name.localeCompare(b.name))
    readonly property var connected: devices.filter(d => d.connected)
    readonly property var paired: devices.filter(d => d.paired && !d.connected)
    readonly property var found: devices.filter(d => !d.paired && !d.connected && d.deviceName !== "")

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
    // One listener per device, apart from the rows, which come and go.
    Instantiator {
        model: Bluetooth.devices
        delegate: Connections {
            required property var modelData
            target: modelData
            function onConnectedChanged() { root.flashFor(modelData.address, modelData.connected ? "Connected" : "Disconnected"); }
            function onPairedChanged() { if (modelData.paired) root.flashFor(modelData.address, "Paired"); }
            function onTrustedChanged() { if (modelData.paired) root.flashFor(modelData.address, modelData.trusted ? "Trusted" : "Not trusted"); }
        }
    }

    // The keys the chosen row takes, named for what they do to it.
    readonly property var hints: {
        const h = [];
        const d = root.sel;
        if (d) {
            h.push(["Enter", d.connected ? "Disconnect" : d.paired ? "Connect" : "Pair"]);
            if (d.paired) h.push(["T", d.trusted ? "Distrust" : "Trust"], ["Del", "Forget"]);
        } else if (root.adapter) {
            h.push(["Space", root.on ? "Turn off" : "Turn on"]);
        }
        if (root.on) h.push(["S", root.adapter.discovering ? "Stop" : "Look"], ["V", root.adapter.discoverable ? "Hide" : "Show"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }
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

    Component.onDestruction: if (adapter && adapter.discovering) adapter.discovering = false

    Keys.onPressed: event => {
        if (!root.on) return;
        if (event.key === Qt.Key_S) { adapter.discovering = !adapter.discovering; event.accepted = true; }
        else if (event.key === Qt.Key_V) { adapter.discoverable = !adapter.discoverable; event.accepted = true; }
    }

    // A device's kind, from the icon name BlueZ gives it.
    function kindOf(d) {
        const i = d.icon || "";
        if (i.indexOf("headphone") >= 0 || i.indexOf("headset") >= 0) return "headphones";
        if (i.indexOf("audio") >= 0) return "speaker";
        if (i.indexOf("mouse") >= 0) return "mouse";
        if (i.indexOf("keyboard") >= 0) return "keyboard";
        if (i.indexOf("phone") >= 0) return "phone";
        return "bluetooth";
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
        else if (!d.paired) { d.trusted = true; d.pair(); }
        else d.connect();
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            title: "Bluetooth"
            onBack: Ui.back()
            Toggle {
                id: radio
                label: "Bluetooth"
                visible: root.adapter !== null
                on: root.on
                onToggled: if (root.adapter) root.adapter.enabled = !root.adapter.enabled
            }
        }

        Label {
            Layout.fillWidth: true
            visible: root.adapter === null
            text: "No Bluetooth adapter found."
            color: Theme.muted
        }
        Label {
            Layout.fillWidth: true
            visible: root.adapter !== null && !root.adapter.enabled
            text: "Bluetooth is off. Space turns it on."
            color: Theme.muted
        }

        // The answer first: how many are connected, and how others see
        // this computer.
        Item {
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            visible: root.on
            implicitHeight: count.implicitHeight + seen.implicitHeight + 2
            Label {
                id: count
                text: root.connected.length === 0 ? "Nothing connected" : root.connected.length + " connected"
                font.pixelSize: Math.round(22 * Appearance.textScale)
                font.weight: Font.DemiBold
                font.features: { "tnum": 1 }
                color: root.connected.length === 0 ? Theme.subtext : Theme.text
            }
            Label {
                id: seen
                anchors.top: count.bottom
                anchors.topMargin: 2
                text: root.adapter && root.adapter.discoverable ? "Others can find “" + root.adapter.name + "”" : "Hidden from other devices"
                small: true
                color: root.adapter && root.adapter.discoverable ? Theme.accent : Theme.muted
            }
        }

        Repeater {
            id: inConnected
            model: root.on ? root.connected : []
            DeviceRow {
                required property var modelData
                Layout.fillWidth: true
                device: modelData
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 8
            visible: root.on && root.paired.length > 0
            text: "Paired"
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

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 8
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

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: root.hints
        }
    }

    // One device: its kind, its name, one quiet word or its battery.
    component DeviceRow: FocusScope {
        id: row
        property var device
        readonly property bool selected: activeFocus
        readonly property bool battery: device && device.connected && device.batteryAvailable
        readonly property bool busy: device && (device.pairing || device.state === BluetoothDeviceState.Connecting || device.state === BluetoothDeviceState.Disconnecting)
        readonly property bool flashing: device && root.flashAddr === device.address
        // Forget waits for a second Delete within three seconds.
        property bool armed: false
        Timer { id: disarm; interval: 3000; onTriggered: row.armed = false }
        Feel { selected: row.selected; busy: row.busy; armed: row.armed }
        implicitHeight: battery ? 52 : 40
        activeFocusOnTab: true
        onActiveFocusChanged: {
            if (activeFocus && device) root.chosen = device.address;
            else armed = false;
        }

        Accessible.role: Accessible.Button
        Accessible.name: device ? device.name : ""
        Accessible.description: device ? (root.word(device) + (battery ? " battery " + Math.round(device.battery * 100) + "%" : "")) : ""
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activate(device); event.accepted = true; }
            else if (event.key === Qt.Key_T && device.paired) { device.trusted = !device.trusted; event.accepted = true; }
            else if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && device.paired) {
                if (row.armed) { row.armed = false; device.forget(); }
                else { row.armed = true; disarm.restart(); }
                event.accepted = true;
            }
            else if (event.key === Qt.Key_Escape && row.armed) { row.armed = false; event.accepted = true; }
            else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) event.accepted = true;
        }
        Icon {
            id: ic
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.topMargin: 10
            name: root.kindOf(row.device)
            size: 16
            color: row.selected ? Theme.accent : (row.device && row.device.connected ? Theme.text : Theme.subtext)
        }
        Label {
            id: nm
            anchors.left: ic.right
            anchors.leftMargin: 10
            anchors.right: tail.left
            anchors.rightMargin: 8
            anchors.verticalCenter: ic.verticalCenter
            elide: Text.ElideRight
            text: row.device ? row.device.name : ""
            color: row.selected ? Theme.text : (row.device && row.device.connected ? Theme.text : Theme.subtext)
        }
        Label {
            id: tail
            anchors.right: parent.right
            anchors.verticalCenter: ic.verticalCenter
            text: row.armed ? "Delete again to forget"
                : row.flashing ? "✓ " + root.flashText
                : row.battery ? Math.round(row.device.battery * 100) + "%"
                : (row.device ? root.word(row.device) + (row.device.paired && !row.device.trusted ? (root.word(row.device) ? " · " : "") + "Not trusted" : "") : "")
            small: true
            font.features: { "tnum": 1 }
            color: row.armed ? Theme.danger : row.flashing ? Theme.success
                : row.battery && row.device.battery <= 0.2 ? Theme.warning : (row.selected ? Theme.accent : Theme.muted)
        }
        // Battery, as clear as the sound bars.
        Item {
            visible: row.battery
            anchors.left: nm.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 8
            height: 6
            Rectangle { anchors.fill: parent; color: Theme.border }
            Rectangle {
                width: parent.width * (row.device ? row.device.battery : 0)
                height: parent.height
                Behavior on width { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
                color: row.device && row.device.battery <= 0.2 ? Theme.warning : (row.selected ? Theme.accent : Theme.text)
            }
        }
        MouseArea {
            anchors.fill: parent
            onClicked: { row.forceActiveFocus(); root.activate(row.device); }
        }
    }
}
