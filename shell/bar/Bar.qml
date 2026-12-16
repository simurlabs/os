import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// The bar (ADR 0187): one square strip along the bottom edge. Left, what
// you work in (the launcher, workspaces, project and branch); middle, the
// time; right, the machine, each part its own cell that opens its own
// panel right above it (Wi-Fi opens Wi-Fi, never a list of everything).
// Every panel also has its key (services/Shortcuts.qml). Nothing here ever
// opens a file or a terminal: settings live in panels.
//
// Its layer keeps the name "simurvan-island" and its handoff step the name
// "island": shell-watch and the desktop's cover look for them (ADR 0036,
// ADR 0074).
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property int barHeight: Layers.bar.height || 40

    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    implicitHeight: barHeight
    exclusiveZone: barHeight
    color: "transparent"
    WlrLayershell.namespace: "simurvan-island"
    WlrLayershell.layer: WlrLayer.Top
    // ADR 0074: the bar is on this screen (the desktop's cover waits for
    // it on every screen): once its window has swapped its first frame,
    // never when it is only made (audit UI-14).
    FirstFrame { onDrawn: Ui.handoffScreen("island") }

    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker { objects: [win.sink] }
    readonly property string screenName: modelData ? modelData.name : ""

    Rectangle {
        id: bar
        anchors.fill: parent
        color: Theme.surface
        // The hairline on top: the bar's one edge against the desktop.
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Theme.borderWidth
            color: Theme.border
        }

        // ---------------------------------------------------------- left
        Row {
            id: left
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom

            // The launcher: a saffron square, the bar's one solid colour.
            Rectangle {
                width: parent.height
                height: parent.height
                color: launchMouse.containsMouse || Ui.launcherOpen ? Qt.lighter(Theme.accent, 1.08) : Theme.accent
                Accessible.role: Accessible.Button
                Accessible.name: "Launcher"
                Accessible.onPressAction: Ui.launcher()
                Behavior on color { ColorAnimation { duration: Theme.motion } }
                Icon { anchors.centerIn: parent; name: "layout-grid"; size: 16; color: Theme.accentInk }
                MouseArea { id: launchMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Ui.launcher() }
            }

            // Workspaces: numbered squares, 1..5 at least (more when used).
            Item {
                width: dots.implicitWidth + 16
                height: parent.height
                Row {
                    id: dots
                    anchors.centerIn: parent
                    spacing: 4
                    Repeater {
                        model: {
                            // The bar section: how many squares at least and at most.
                            const lo = Layers.bar.workspaces_min || 5;
                            const hi = Layers.bar.workspaces_max || 10;
                            const used = Hyprland.workspaces.values.filter(w => w.id > 0);
                            const max = Math.max(lo, ...used.map(w => w.id));
                            return Array.from({ length: Math.min(max, hi) }, (_, i) => i + 1);
                        }
                        Rectangle {
                            required property int modelData
                            readonly property var ws: Hyprland.workspaces.values.find(w => w.id === modelData)
                            readonly property bool active: !!(Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.id === modelData)
                            readonly property bool used: !!(ws && ws.toplevels.values.length > 0)
                            width: 22
                            height: 22
                            radius: Theme.radiusControl
                            color: active ? Theme.accent : (wsMouse.containsMouse ? Theme.raised : "transparent")
                            border.color: active ? Theme.accent : (used ? Theme.border : "transparent")
                            border.width: Theme.borderWidth
                            // For a screen reader (audit UI-6): a square says nothing there.
                            Accessible.role: Accessible.Button
                            Accessible.name: "Workspace " + modelData + (active ? ", current" : "")
                            Accessible.onPressAction: Hypr.focusWorkspace(modelData)
                            Behavior on color { ColorAnimation { duration: Theme.motion } }
                            Text {
                                anchors.centerIn: parent
                                text: parent.modelData
                                font.family: Theme.fontMono
                                font.pixelSize: 11
                                font.weight: parent.active ? Font.Bold : Font.Medium
                                color: parent.active ? Theme.accentInk : (parent.used ? Theme.text : Theme.muted)
                            }
                            MouseArea { id: wsMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Hypr.focusWorkspace(parent.modelData) }
                        }
                    }
                }
            }
            Sep {}

            // Project, branch and changed files: one cell, the switcher.
            BarCell {
                id: cell2
                label: "Project: " + (Projects.current ? Projects.current.name : "none")
                    + (Projects.branch !== "" ? ", branch " + Projects.branch : "")
                    + (Projects.changes > 0 ? ", " + Projects.changes + " changed files" : "") + ". Switch project"
                lit: Ui.switcher
                screenName: win.screenName
                onClicked: Ui.toggleSwitcher()
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 8; height: 8
                    radius: Theme.radiusControl
                    color: Theme.accent
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Projects.current ? Projects.current.name : "~"
                    strong: true
                    font.pixelSize: 13
                    color: Theme.text
                }
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.branch !== ""
                    name: "git-branch"; size: 14; color: Theme.muted
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.branch !== ""
                    text: Projects.branch
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    color: Theme.subtext
                    width: Math.min(implicitWidth, 160)
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.changes > 0
                    text: "+" + Projects.changes
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    strong: true
                    color: Theme.turquoise
                }
            }
            Sep { visible: Focus.running }

            // Focus timer: a bar that empties, and the time left.
            BarCell {
                id: cell3
                visible: Focus.running
                label: "Focus timer, " + Focus.label
                onClicked: Focus.toggle()
                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 36; height: 4
                    Rectangle { anchors.fill: parent; color: Theme.border }
                    Rectangle { width: parent.width * Focus.progress; height: parent.height; color: Theme.accent }
                }
                Label { anchors.verticalCenter: parent.verticalCenter; text: Focus.label; font.family: Theme.fontMono; font.pixelSize: 12; color: Theme.text }
            }
        }

        // -------------------------------------------------------- middle
        // The time, and under it the date: the calendar.
        BarCell {
            id: clock
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            page: "calendar"
            screenName: win.screenName
            label: "Calendar, " + Clock.time
            readonly property bool persian: Layers.bar.date === "jalali"
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: Clock.time
                strong: true
                font.family: Theme.fontMono
                font.pixelSize: 13
                color: clock.lit ? Theme.accent : Theme.text
            }
            Label {
                // The bar section: "date" is "gregorian" (the default),
                // "jalali" (the machine layer's in Asia/Tehran, ADR 0138)
                // or "none".
                anchors.verticalCenter: parent.verticalCenter
                visible: Layers.bar.date !== "none"
                text: clock.persian ? Clock.dateFa : Clock.dateEn
                font.family: clock.persian ? Theme.fontFa : Theme.font
                font.pixelSize: 12
                color: Theme.muted
                LayoutMirroring.enabled: clock.persian
            }
        }

        // --------------------------------------------------------- right
        Row {
            id: right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom

            // Do not disturb, while it is on.
            BarCell {
                id: cell4
                visible: Status.dnd === true
                page: "quick"
                screenName: win.screenName
                label: "Do not disturb is on"
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "bell-off"; size: 16; color: cell4.ink }
            }

            // The system tray: apps that live in the background. Loaded a
            // moment after the bar, like Bluetooth (it asks D-Bus).
            Loader {
                height: parent.height
                width: item && item.visible ? item.implicitWidth : 0
                visible: width > 0
                active: bluetoothLater.done
                asynchronous: true
                source: "Tray.qml"
                onLoaded: item.barWindow = win
            }

            // Brightness, on a screen whose backlight we can set: scroll
            // over it to change it, click for the display panel.
            BarCell {
                id: light
                visible: Status.brightness !== null
                page: "display"
                screenName: win.screenName
                label: "Brightness, " + (Status.brightness || 0) + " percent"
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "sun"; size: 16; color: light.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Math.round(Status.brightness || 0)
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    color: light.ink
                }
                WheelHandler {
                    onWheel: event => Status.setBrightness(Math.max(1, Math.min(100, (Status.brightness || 0) + (event.angleDelta.y > 0 ? 5 : -5))))
                }
            }

            // Sound: the icon and the level.
            BarCell {
                id: cell5
                visible: win.sink !== null && win.sink.audio !== null
                readonly property bool muted: win.sink && win.sink.audio && (win.sink.audio.muted || win.sink.audio.volume === 0)
                page: "sound"
                screenName: win.screenName
                label: "Sound, " + (muted ? "muted" : Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100) + " percent")
                Icon { anchors.verticalCenter: parent.verticalCenter; name: cell5.muted ? "volume-x" : "volume"; size: 16; color: cell5.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: !cell5.muted
                    text: Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100)
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    color: cell5.ink
                }
            }

            // Bluetooth: Quickshell's Bluetooth is asked a moment after the
            // bar is up, never while the shell loads (a missing BlueZ must
            // not hold the first frame, as with power profiles: ADR 0036).
            Loader {
                height: parent.height
                width: item && item.visible ? item.implicitWidth : 0
                visible: width > 0
                active: bluetoothLater.done
                asynchronous: true
                source: "BluetoothCell.qml"
                onLoaded: item.screenName = Qt.binding(() => win.screenName)
                Timer { id: bluetoothLater; property bool done: false; interval: 1500; running: true; onTriggered: done = true }
            }

            // Wi-Fi: the icon and the network's name.
            BarCell {
                id: cell6
                visible: Status.wifi !== null
                readonly property bool off: Status.wifi !== null && (!Status.wifi.enabled || !Status.wifi.ssid)
                page: "wifi"
                screenName: win.screenName
                label: "Wi-Fi, " + (off || !Status.wifi ? "not connected" : Status.wifi.ssid)
                WifiIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    off: cell6.off
                    level: Status.wifiLevel
                    color: cell6.ink
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: !cell6.off
                    text: Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : ""
                    font.pixelSize: 12
                    color: cell6.ink
                    width: Math.min(implicitWidth, 120)
                }
            }

            // Battery: the level, red when low.
            BarCell {
                id: cell7
                visible: Status.battery !== null
                readonly property bool charging: Status.battery !== null && Status.battery.state === "charging"
                page: "battery"
                screenName: win.screenName
                alert: Status.battery !== null && Status.battery.low && !charging
                label: "Battery, " + (Status.battery ? Status.battery.percent : 0) + " percent" + (charging ? ", charging" : "")
                BatteryIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    percent: Status.battery ? Status.battery.percent : 0
                    charging: cell7.charging
                    color: cell7.ink
                    boltColor: cell7.alert ? Theme.danger : Theme.success
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Status.battery ? Status.battery.percent : ""
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    color: cell7.ink
                }
            }

            // Quick settings: always there, so a machine with nothing to
            // report (a desktop on a cable, a virtual machine) still has
            // its door.
            BarCell {
                id: cell8
                page: "quick"
                screenName: win.screenName
                label: "Quick settings"
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "settings"; size: 16; color: cell8.ink }
            }
            Sep {}

            // Power: lock, sleep, log out, restart, shut down.
            BarCell {
                id: cell9
                page: "power"
                screenName: win.screenName
                label: "Power"
                horizontalPadding: 13
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "power"; size: 16; color: cell9.lit ? Theme.danger : cell9.ink }
            }
        }
    }

    // A hairline between groups of cells.
    component Sep: Rectangle {
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        width: Theme.borderWidth
        height: 16
        color: Theme.border
    }
}
