import QtQuick
import Quickshell.Bluetooth
import qs.services
import qs.components

// The bar's Bluetooth cell (ADR 0187): loaded by Bar.qml a moment after the
// bar is up. Hidden on a machine with no adapter; the number of connected
// devices beside the icon while any is.
BarCell {
    id: root
    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property int connected: Bluetooth.devices.values.filter(d => d.connected).length
    readonly property bool on: adapter !== null && adapter.enabled
    // Whether it has anything to show; Bar.qml's Loader sizes it by this
    // (ADR 0263), since `visible` reads false while that Loader is hidden.
    readonly property bool shown: adapter !== null
    visible: shown
    page: "bluetooth"
    letter: "B"
    label: "Bluetooth, " + (!on ? "off" : connected > 0 ? connected + " connected" : "on")
    Icon {
        anchors.verticalCenter: parent.verticalCenter
        name: root.on ? "bluetooth" : "bluetooth-off"
        size: 16
        color: root.ink
    }
    Label {
        anchors.verticalCenter: parent.verticalCenter
        visible: root.connected > 0
        text: root.connected
        font.family: Theme.font
        font.features: { "tnum": 1 }
        font.pixelSize: 12
        color: root.ink
    }
}
