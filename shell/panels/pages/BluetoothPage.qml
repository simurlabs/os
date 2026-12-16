import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell.Bluetooth
import qs.services
import qs.components

// Bluetooth (ADR 0199), plain: what is connected with its battery, what is
// paired, what is nearby. One row per device, its name and one quiet word;
// a connected device with a battery shows it as a clear bar.
// Enter connects or disconnects (pairs a new device first), T trusts,
// Delete forgets, S scans, V makes this computer visible to others.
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
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent) if (p === col) return true;
        return false;
    }

    // When the focused row is made again the keyboard has nowhere to be:
    // it goes back to the chosen device.
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            if (root.Window.activeFocusItem === null && root.chosen !== "") root.refind();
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

        // This computer, as others see it.
        Label {
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            visible: root.on
            text: root.adapter && root.adapter.discoverable ? "Visible as “" + root.adapter.name + "”" : "Not visible to others"
            small: true
            color: root.adapter && root.adapter.discoverable ? Theme.accent : Theme.muted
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
            note: root.adapter && root.adapter.discovering ? "Looking…" : (root.found.length === 0 ? "S looks for devices" : "")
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
            hints: [["Enter", "Connect"], ["T", "Trust"], ["Del", "Forget"], ["S", "Look"], ["V", "Visible"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }

    // One device: its kind, its name, one quiet word or its battery.
    component DeviceRow: FocusScope {
        id: row
        property var device
        readonly property bool selected: activeFocus
        readonly property bool battery: device && device.connected && device.batteryAvailable
        implicitHeight: battery ? 52 : 40
        activeFocusOnTab: true
        onActiveFocusChanged: if (activeFocus && device) root.chosen = device.address

        Accessible.role: Accessible.Button
        Accessible.name: device ? device.name : ""
        Accessible.description: device ? (root.word(device) + (battery ? " battery " + Math.round(device.battery * 100) + "%" : "")) : ""
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.activate(device); event.accepted = true; }
            else if (event.key === Qt.Key_T && device.paired) { device.trusted = !device.trusted; event.accepted = true; }
            else if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && device.paired) { device.forget(); event.accepted = true; }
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
            text: row.battery ? Math.round(row.device.battery * 100) + "%" : (row.device ? root.word(row.device) + (row.device.paired && !row.device.trusted ? (root.word(row.device) ? " · " : "") + "Not trusted" : "") : "")
            small: true
            font.features: { "tnum": 1 }
            color: row.battery && row.device.battery <= 0.2 ? Theme.warning : (row.selected ? Theme.accent : Theme.muted)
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
                color: row.device && row.device.battery <= 0.2 ? Theme.warning : (row.selected ? Theme.accent : Theme.text)
            }
        }
        MouseArea {
            anchors.fill: parent
            onClicked: { row.forceActiveFocus(); root.activate(row.device); }
        }
    }
}
