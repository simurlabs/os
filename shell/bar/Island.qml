import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// The Context Island: one floating pill at the bottom center. Project and
// branch, workspaces, the focus timer, status icons and the clock. Status
// is icons only; clicking them (or MOD+comma) opens quick settings.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    anchors.bottom: true
    implicitWidth: island.width + 48      // room for the shadow
    implicitHeight: 56 + 14 + 26
    exclusiveZone: 56 + 14
    color: "transparent"
    WlrLayershell.namespace: "simurvan-island"
    WlrLayershell.layer: WlrLayer.Top
    // ADR 0074: the island is on this screen (the desktop's cover waits
    // for it on every screen): once its window has swapped its first
    // frame, never when it is only made (audit UI-14).
    FirstFrame { onDrawn: Ui.handoffScreen("island") }

    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker { objects: [win.sink] }

    Card {
        id: island
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14
        width: row.implicitWidth + 12
        height: 56
        radius: 28

        Row {
            id: row
            anchors.centerIn: parent
            spacing: 6

            // Project
            Pill {
                fill: Theme.accentSoft
                visible: true
                label: "Project: " + (Projects.current ? Projects.current.name : "none") + ". Switch project"
                onClicked: Ui.toggleSwitcher()
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    name: Projects.current && Projects.current.icon && Projects.current.icon !== "" ? Projects.current.icon : (Projects.current ? "code" : "home")
                    color: Theme.accent
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Projects.current ? Projects.current.name : "~"
                    strong: true
                    font.pixelSize: 15
                    color: Theme.accent
                }
            }

            // Branch and changed files
            Pill {
                visible: Projects.branch !== ""
                label: "Branch " + Projects.branch + (Projects.changes > 0 ? ", " + Projects.changes + " changed files" : "")
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "git-branch"; color: Theme.subtext }
                Label { anchors.verticalCenter: parent.verticalCenter; text: Projects.branch; font.pixelSize: 15; width: Math.min(implicitWidth, 160) }
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.changes > 0
                    width: changesText.implicitWidth + 14
                    height: 20
                    radius: 10
                    color: Theme.turquoiseSoft
                    Label { id: changesText; anchors.centerIn: parent; text: "+" + Projects.changes; font.pixelSize: 12; strong: true; color: Theme.turquoise }
                }
            }

            // Workspaces 1..5 (more when used)
            Item {
                width: dots.implicitWidth + 20
                height: 44
                Row {
                    id: dots
                    anchors.centerIn: parent
                    spacing: 6
                    Repeater {
                        model: {
                            // The bar section: how many dots at least and at most.
                            const lo = Layers.bar.workspaces_min || 5;
                            const hi = Layers.bar.workspaces_max || 10;
                            const used = Hyprland.workspaces.values.filter(w => w.id > 0);
                            const max = Math.max(lo, ...used.map(w => w.id));
                            return Array.from({ length: Math.min(max, hi) }, (_, i) => i + 1);
                        }
                        Rectangle {
                            required property int modelData
                            readonly property var ws: Hyprland.workspaces.values.find(w => w.id === modelData)
                            readonly property bool active: Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.id === modelData
                            anchors.verticalCenter: parent.verticalCenter
                            width: active ? 22 : 7
                            height: 7
                            radius: 4
                            color: active ? Theme.accent : (ws && ws.toplevels.values.length > 0 ? Theme.muted : Theme.border)
                            // For a screen reader (audit UI-6): a dot says nothing there.
                            Accessible.role: Accessible.Button
                            Accessible.name: "Workspace " + modelData + (active ? ", current" : "")
                            Accessible.onPressAction: Hypr.focusWorkspace(modelData)
                            Behavior on width { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
                            MouseArea { anchors.fill: parent; anchors.margins: -6; onClicked: Hypr.focusWorkspace(parent.modelData) }
                        }
                    }
                }
            }

            // Focus timer
            Pill {
                visible: Focus.running
                label: "Focus timer, " + Focus.label
                onClicked: Focus.toggle()
                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 22
                    height: 22
                    Canvas {
                        id: ring
                        anchors.fill: parent
                        renderStrategy: Canvas.Cooperative
                        property real p: Focus.progress
                        property color track: Theme.border
                        property color ink: Theme.accent
                        onPChanged: requestPaint()
                        onInkChanged: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d");
                            ctx.reset();
                            ctx.lineWidth = 1.75 * width / 24;
                            ctx.lineCap = "round";
                            const r = width / 2 - ctx.lineWidth;
                            ctx.strokeStyle = track;
                            ctx.beginPath(); ctx.arc(width / 2, height / 2, r, 0, 2 * Math.PI); ctx.stroke();
                            ctx.strokeStyle = ink;
                            ctx.beginPath(); ctx.arc(width / 2, height / 2, r, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * p); ctx.stroke();
                        }
                    }
                }
                Label { anchors.verticalCenter: parent.verticalCenter; text: Focus.label; font.pixelSize: 15; font.features: { "tnum": 1 } }
            }

            // Status: icons only
            Pill {
                id: status
                readonly property bool alert: Status.battery !== null && Status.battery.low
                readonly property bool open: Ui.page !== ""
                fill: alert ? Theme.dangerSoft : (open ? Theme.accentSoft : Theme.raised)
                ink: alert ? Theme.danger : (open ? Theme.accent : Theme.subtext)
                spacing: 16
                horizontalPadding: 18
                label: "Quick settings" + (alert ? ", battery low" : "")
                onClicked: Ui.toggle("quick")

                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: win.sink !== null && win.sink.audio !== null
                    name: win.sink && win.sink.audio && (win.sink.audio.muted || win.sink.audio.volume === 0) ? "volume-x" : "volume"
                    color: status.ink
                }
                WifiIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Status.wifi !== null
                    off: Status.wifi !== null && (!Status.wifi.enabled || !Status.wifi.ssid)
                    level: Status.wifiLevel
                    color: status.ink
                }
                BatteryIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Status.battery !== null
                    percent: Status.battery ? Status.battery.percent : 0
                    charging: Status.battery !== null && Status.battery.state === "charging"
                    color: status.ink
                    boltColor: status.alert ? Theme.danger : Theme.success
                }
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Status.dnd === true
                    name: "bell-off"
                    color: status.ink
                }
                // A machine with nothing to report (a desktop on a cable, a
                // VM) still gets a visible door to quick settings, never an
                // empty pill.
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: !(win.sink !== null && win.sink.audio !== null) && Status.wifi === null
                        && Status.battery === null && Status.dnd !== true
                    name: "settings"
                    color: status.ink
                }
            }

            // Clock and date
            Item {
                width: clockCol.implicitWidth + 22
                height: 44
                Column {
                    id: clockCol
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    Label {
                        anchors.right: parent.right
                        text: Clock.time
                        strong: true
                        font.pixelSize: 16
                        font.features: { "tnum": 1 }
                    }
                    Label {
                        // The bar section: "date" is "gregorian" (the
                        // default), "jalali" (the machine layer's in
                        // Asia/Tehran, ADR 0138) or "none".
                        readonly property bool persian: Layers.bar.date === "jalali"
                        anchors.right: parent.right
                        visible: Layers.bar.date !== "none"
                        text: persian ? Clock.dateFa : Clock.dateEn
                        font.family: persian ? Theme.fontFa : Theme.font
                        font.pixelSize: 12
                        color: Theme.muted
                        horizontalAlignment: Text.AlignRight
                        LayoutMirroring.enabled: persian
                    }
                }
                MouseArea { anchors.fill: parent; onClicked: Ui.toggle("power") }
            }
        }
    }
}
