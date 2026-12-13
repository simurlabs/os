import QtQuick
import QtQuick.Layouts
import Quickshell.Services.Pipewire
import Quickshell.Bluetooth
import qs.services
import qs.components

// Quick settings: the four switches, volume and brightness, nearby Wi-Fi,
// battery and power profile. Each tile opens its own page with Enter.
FocusScope {
    id: root
    property Item first: wifiTile
    implicitHeight: col.implicitHeight

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var adapter: Bluetooth.defaultAdapter
    PwObjectTracker { objects: [root.sink] }

    Component.onCompleted: Status.scan(false)

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 8
            rowSpacing: 8

            Tile {
                id: wifiTile
                Layout.fillWidth: true
                title: "Wi-Fi"
                subtitle: !Status.wifi ? "Unavailable" : !Status.wifi.enabled ? "Off" : (Status.wifi.ssid || "Not connected")
                on: Status.wifi !== null && Status.wifi.enabled
                available: Status.wifi !== null
                glyph: Component { WifiIcon { level: Status.wifiLevel || 3; off: !wifiTile.on; color: wifiTile.ink } }
                onToggled: Status.setWifi(!on)
                onOpened: Ui.open("wifi", "quick")
                KeyNavigation.right: btTile
                KeyNavigation.down: dndTile
            }
            Tile {
                id: btTile
                Layout.fillWidth: true
                title: "Bluetooth"
                readonly property var connected: Bluetooth.devices.values.filter(d => d.connected)
                subtitle: !root.adapter ? "Unavailable" : !root.adapter.enabled ? "Off" : (connected.length > 0 ? connected[0].name : "On")
                on: root.adapter !== null && root.adapter.enabled
                available: root.adapter !== null
                icon: on ? "bluetooth" : "bluetooth-off"
                onToggled: if (root.adapter) root.adapter.enabled = !root.adapter.enabled
                onOpened: Ui.open("bluetooth", "quick")
                KeyNavigation.left: wifiTile
                KeyNavigation.down: nightTile
            }
            Tile {
                id: dndTile
                Layout.fillWidth: true
                title: "Do not disturb"
                subtitle: Status.dnd === null ? "Unavailable" : (Status.dnd ? "On" : "Off")
                on: Status.dnd === true
                available: Status.dnd !== null
                icon: on ? "bell-off" : "bell"
                onToggled: Status.setDnd(!on)
                onOpened: Status.setDnd(!on)
                KeyNavigation.right: nightTile
                KeyNavigation.up: wifiTile
                Keys.onDownPressed: nightTile.nextItemInFocusChain(true).forceActiveFocus()
            }
            Tile {
                id: nightTile
                Layout.fillWidth: true
                title: "Night light"
                subtitle: Status.nightLight ? "Warm, 4500 K" : "Off"
                on: Status.nightLight
                icon: "moon"
                onToggled: Status.setNightLight(!on)
                onOpened: Ui.open("display", "quick")
                KeyNavigation.left: dndTile
                KeyNavigation.up: btTile
                Keys.onDownPressed: nightTile.nextItemInFocusChain(true).forceActiveFocus()
            }
        }

        SliderRow {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: root.sink !== null && root.sink.audio !== null
            label: "Volume"
            icon: root.sink && root.sink.audio && root.sink.audio.muted ? "volume-x" : "volume"
            value: root.sink && root.sink.audio ? root.sink.audio.volume * 100 : 0
            dim: root.sink !== null && root.sink.audio !== null && root.sink.audio.muted
            onMoved: v => { if (root.sink && root.sink.audio) { root.sink.audio.muted = false; root.sink.audio.volume = v / 100; } }
            onIconClicked: if (root.sink && root.sink.audio) root.sink.audio.muted = !root.sink.audio.muted
        }
        SliderRow {
            Layout.fillWidth: true
            visible: Status.brightness !== null
            label: "Brightness"
            icon: "sun"
            minimum: 5
            value: Status.brightness || 0
            onMoved: v => Status.setBrightness(v)
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            text: "Wi-Fi networks"
            note: Status.scanning ? "Scanning…" : (Status.networks.length + " found")
        }
        Repeater {
            model: Status.wifi && Status.wifi.enabled ? Status.networks.slice(0, 4) : []
            WifiRow { Layout.fillWidth: true }
        }
        ListRow {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            title: Status.networks.length > 4 ? "All networks" : "Hidden network…"
            leading: Component { Icon { name: Status.networks.length > 4 ? "chevron-right" : "plus"; color: Theme.subtext } }
            onActivated: Ui.open("wifi", "quick")
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: Status.battery !== null
            text: "Battery"
            note: Status.battery ? Format.batteryNote(Status.battery) : ""
        }
        Row {
            Layout.fillWidth: true
            visible: Status.battery !== null
            spacing: 10
            BatteryIcon {
                anchors.verticalCenter: parent.verticalCenter
                percent: Status.battery ? Status.battery.percent : 0
                charging: Status.battery !== null && Status.battery.state === "charging"
                color: Status.battery && Status.battery.low ? Theme.danger : Theme.subtext
                boltColor: Theme.success
            }
            Label { anchors.verticalCenter: parent.verticalCenter; text: (Status.battery ? Status.battery.percent : 0) + "%"; strong: true }
            Label { anchors.verticalCenter: parent.verticalCenter; text: Status.battery ? Format.batteryState(Status.battery) : ""; color: Theme.muted }
        }
        Segmented {
            Layout.fillWidth: true
            visible: Status.powerProfile !== null
            label: "Power profile"
            options: Format.profiles
            current: Status.powerProfile || ""
            onChosen: id => Status.setProfile(id)
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["↑↓", "Move"], ["Space", "Toggle"], ["Enter", "Open"], ["Esc", "Close"]]
        }
    }
}
