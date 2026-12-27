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
    // disabled while off; a connected device adds a dot under it, and the
    // label still says connected or searching.
    // The glyph and, under it, a small saffron dot while a device is
    // connected (Saman, ADR 0347). The dot is a sibling of the glyph, never
    // drawn into it (the glyph renders in its own 16 px layer), so the icon
    // keeps the source's shape and sharpness; whole pixels, 2 under it, in
    // the bar's padding, outside the cell's size so nothing moves.
    Item {
        implicitWidth: glyph.implicitWidth
        implicitHeight: glyph.implicitHeight
        CosmicGlyph {
            id: glyph
            name: root.on ? "bluetooth-active" : "bluetooth-disabled"
            size: Theme.barIcon
            color: root.ink
        }
        Rectangle {
            id: linked
            visible: root.on && root.connected > 0
            width: Math.round(Theme.barIcon / 4)
            height: width
            radius: width / 2
            anchors.top: glyph.bottom
            anchors.topMargin: Math.round(Theme.barIcon / 8)
            anchors.horizontalCenter: glyph.horizontalCenter
            color: Theme.accent
        }
    }
}
