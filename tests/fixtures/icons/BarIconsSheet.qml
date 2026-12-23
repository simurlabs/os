import QtQuick
import "../../../shell/components" as C

// Every icon the bar's end shows (ADR 0284), as Bar.qml draws them (`fit`
// on the shell's own icons), at `s`: each in a cell of 2 s, on one row.
// tests/shell_bar_icons_test.sh measures each one's ink.
Rectangle {
    id: sheet
    property real s: 32
    readonly property color ink: "#E8E6E1"
    readonly property int count: row.children.length - 1
    width: count * s * 2
    height: s * 2
    color: "#1A1D24"
    Row {
        id: row
        Repeater {
            model: ["monitor", "bell", "bell-off", "moon", "coffee", "mic", "camera", "video", "play", "download"]
            Item {
                width: sheet.s * 2
                height: sheet.s * 2
                C.Icon { anchors.centerIn: parent; name: modelData; size: sheet.s; color: sheet.ink }
            }
        }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.WifiIcon { anchors.centerIn: parent; fit: true; level: 3; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.WifiIcon { anchors.centerIn: parent; fit: true; off: true; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.SoundIcon { anchors.centerIn: parent; fit: true; volume: 0.9; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.SoundIcon { anchors.centerIn: parent; fit: true; muted: true; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BluetoothIcon { anchors.centerIn: parent; fit: true; on: true; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BluetoothIcon { anchors.centerIn: parent; fit: true; connected: true; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BluetoothIcon { anchors.centerIn: parent; fit: true; searching: true; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BluetoothIcon { anchors.centerIn: parent; fit: true; on: false; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BatteryIcon { anchors.centerIn: parent; fit: true; percent: 100; size: sheet.s; color: sheet.ink } }
        Item { width: sheet.s * 2; height: sheet.s * 2; C.BatteryIcon { anchors.centerIn: parent; fit: true; percent: 40; charging: true; size: sheet.s; color: sheet.ink } }
    }
}
