import QtQuick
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
    visible: shown
    page: "bluetooth"
    letter: "B"
    label: "Bluetooth, " + (!on ? "off" : connected > 0 ? connected + " connected" : adapter.discovering ? "searching" : "on")
    // COSMIC's Bluetooth applet's two states (ADR 0347): active while on,
    // disabled while off; the label still says connected or searching.
    CosmicGlyph {
        name: root.on ? "bluetooth-active" : "bluetooth-disabled"
        size: Theme.barIcon
        color: root.ink
    }
}
