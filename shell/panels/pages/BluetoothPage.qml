import QtQuick
import QtQuick.Layouts
import Quickshell.Bluetooth
import qs.services
import qs.components

// Bluetooth: the adapter, paired devices, and devices found by a scan.
// Enter connects or disconnects (pairs a new device first). S scans.
// Delete forgets a paired device.
FocusScope {
    id: root
    property Item first: root.adapter ? radio : null
    implicitHeight: col.implicitHeight

    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property var devices: Bluetooth.devices.values
        .slice()
        .sort((a, b) => (b.connected - a.connected) || (b.paired - a.paired) || a.name.localeCompare(b.name))
    readonly property var paired: devices.filter(d => d.paired)
    readonly property var found: devices.filter(d => !d.paired && d.name !== "")

    Component.onDestruction: if (adapter && adapter.discovering) adapter.discovering = false

    Keys.onPressed: event => {
        if (event.key === Qt.Key_S && adapter && adapter.enabled) {
            adapter.discovering = !adapter.discovering; event.accepted = true;
        }
    }

    function iconFor(d) {
        const i = d.icon || "";
        if (i.indexOf("audio") >= 0 || i.indexOf("headset") >= 0 || i.indexOf("headphone") >= 0) return "headphones";
        return "bluetooth";
    }
    function stateFor(d) {
        if (d.pairing) return "Pairing…";
        if (d.state === BluetoothDeviceState.Connecting) return "Connecting…";
        if (d.state === BluetoothDeviceState.Disconnecting) return "Disconnecting…";
        if (d.connected) return d.batteryAvailable ? ("Connected · " + Math.round(d.battery * 100) + "%") : "Connected";
        return d.paired ? "Paired" : "";
    }
    function activate(d) {
        if (d.connected) d.disconnect();
        else if (!d.paired) { d.trusted = true; d.pair(); }
        else d.connect();
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader {
            Layout.fillWidth: true
            title: "Bluetooth"
            onBack: Ui.back()
            Toggle {
                id: radio
                label: "Bluetooth"
                visible: root.adapter !== null
                on: root.adapter !== null && root.adapter.enabled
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

        SectionTitle {
            Layout.fillWidth: true
            visible: root.adapter !== null && root.adapter.enabled && root.paired.length > 0
            text: "My devices"
        }
        Repeater {
            model: root.adapter && root.adapter.enabled ? root.paired : []
            ListRow {
                required property var modelData
                Layout.fillWidth: true
                title: modelData.name
                current: modelData.connected
                detail: root.stateFor(modelData)
                leading: Component { Icon { name: root.iconFor(modelData); color: modelData.connected ? Theme.accent : Theme.subtext } }
                onActivated: root.activate(modelData)
                onRemoved: modelData.forget()
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: root.adapter !== null && root.adapter.enabled
            text: "Nearby"
            note: root.adapter && root.adapter.discovering ? "Scanning…" : ""
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 220
            visible: root.adapter !== null && root.adapter.enabled
            Repeater {
                model: root.found
                ListRow {
                    required property var modelData
                    width: parent ? parent.width : 0
                    title: modelData.name
                    detail: root.stateFor(modelData)
                    leading: Component { Icon { name: root.iconFor(modelData); color: Theme.subtext } }
                    onActivated: root.activate(modelData)
                }
            }
            ListRow {
                width: parent ? parent.width : 0
                title: root.adapter && root.adapter.discovering ? "Stop scanning" : "Scan for devices"
                leading: Component { Icon { name: "refresh"; color: Theme.subtext } }
                onActivated: if (root.adapter) root.adapter.discovering = !root.adapter.discovering
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["Enter", "Connect"], ["S", "Scan"], ["Del", "Forget"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
