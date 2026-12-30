import QtQuick
import Quickshell
import Quickshell.Bluetooth
import qs.services
import qs.components

// The bar's Bluetooth cell (ADR 0187): loaded by Bar.qml a moment after the
// bar is up. Hidden on a machine with no adapter. The icon says the state
// (ADR 0272): connected, searching, on or off; no number beside it.
BarCell {
    id: root
    readonly property var adapter: Bluetooth.defaultAdapter
    readonly property int connected: Bluetooth.devices.values.filter(d => d.connected).length
    readonly property bool on: adapter !== null && adapter.enabled
    // Whether it has anything to show; Bar.qml's Loader sizes it by this
    // (ADR 0263), since `visible` reads false while that Loader is hidden.
    readonly property bool shown: adapter !== null
    // The bar's shade on a bar with no strip (ADR 0377), set by Bar.qml.
    property color shade: "transparent"
    visible: shown
    page: "bluetooth"
    letter: "B"
    label: "Bluetooth, " + (!on ? "off" : connected > 0 ? connected + " connected" : adapter.discovering ? "searching" : "on")
    BluetoothIcon {
        tall: Theme.barGlyphTall
        on: root.on
        connected: root.connected > 0
        searching: root.on && root.adapter.discovering
        size: Theme.barIcon
        fit: true
        // Snapped on the screen's own pixels (ADR 0347).
        ratio: QsWindow.window && QsWindow.window.devicePixelRatio > 0 ? QsWindow.window.devicePixelRatio : 1
        color: root.ink
        shade: root.shade
    }
}
