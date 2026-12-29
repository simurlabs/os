import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// The OSD (ADR 0193): what a key just changed, for a moment, on the
// screen in use, on the bar's side. Sound, microphone, brightness and the
// keyboard layout. A square card: the icon, what it is, the value in
// mono, and a saffron level line that slides to the new value. Nothing
// shows for the first two seconds (the values arriving at start are not
// changes), and it takes no input: it never stands in the way.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var source: Pipewire.defaultAudioSource
    PwObjectTracker { objects: [win.sink, win.source] }

    // What is shown: kind ("sound", "mic", "brightness", "layout").
    property string kind: ""
    property string icon: "volume"
    property string title: ""
    property string value: ""
    property real level: -1     // 0..1, or -1 for none (a layout)
    property bool alert: false
    property bool shown: false
    property bool ready: false

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name

    function show(k, ic, t, v, l, a) {
        if (!ready || !onThisScreen) return;
        kind = k; icon = ic; title = t; value = v; level = l; alert = a;
        shown = true;
        hide.restart();
    }

    Timer { interval: 2000; running: true; onTriggered: win.ready = true }
    Timer { id: hide; interval: 1400; onTriggered: win.shown = false }

    readonly property real vol: sink && sink.audio ? sink.audio.volume : 0
    readonly property bool muted: !!(sink && sink.audio && sink.audio.muted)
    onVolChanged: show("sound", muted ? "volume-x" : "volume", "Volume", muted ? "Muted" : Math.round(vol * 100) + "%", Math.min(1, vol), muted)
    onMutedChanged: show("sound", muted ? "volume-x" : "volume", "Volume", muted ? "Muted" : Math.round(vol * 100) + "%", Math.min(1, vol), muted)
    readonly property bool micMuted: !!(source && source.audio && source.audio.muted)
    onMicMutedChanged: show("mic", micMuted ? "mic-off" : "mic", "Microphone", micMuted ? "Muted" : "On", -1, micMuted)
    Connections {
        target: Status
        function onBrightnessChanged() {
            if (Status.brightness !== null)
                win.show("brightness", "sun", "Brightness", Math.round(Status.brightness) + "%", Status.brightness / 100, false);
        }
    }
    Connections {
        target: Keyboard
        function onCurrentShortChanged() {
            if (Keyboard.layouts.length > 1 && Keyboard.current)
                win.show("layout", "keyboard", Keyboard.titleOf(Keyboard.current), Keyboard.currentShort, -1, false);
        }
    }

    WlrLayershell.namespace: "simurvan-osd"
    WlrLayershell.layer: WlrLayer.Overlay
    exclusionMode: ExclusionMode.Ignore
    anchors.bottom: !Ui.barOnTop
    anchors.top: Ui.barOnTop
    // 16 px clear of the bar (ADR 0239: 34 px tall unless the bar section
    // says); with the bar on a side, 32 px over the bottom (ADR 0282).
    margins.bottom: Ui.barEdge === "bottom" ? Ui.barThickness + 16 : (Ui.barOnTop ? 0 : 32)
    margins.top: Ui.barOnTop ? Ui.barThickness + 16 : 0
    implicitWidth: 320
    implicitHeight: 64
    color: "transparent"
    mask: Region {}
    visible: card.opacity > 0

    Rectangle {
        id: card
        anchors.fill: parent
        // Rounded corners and Glass (ADR 0371), as the menu and the panels.
        radius: Appearance.corner
        color: Appearance.glassy(Theme.surface)
        // No line around it (ADR 0247); a line of danger only to warn.
        border.color: Theme.danger
        border.width: win.alert ? 2 : 0
        opacity: win.shown ? 1 : 0
        // It rises a few pixels from the bar's side as it appears.
        transform: Translate { y: win.shown ? 0 : (Ui.barOnTop ? -6 : 6); Behavior on y { NumberAnimation { duration: Theme.motion } } }
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }

        Icon {
            id: ic
            x: 16
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: win.level >= 0 ? -4 : 0
            name: win.icon
            size: 20
            color: win.alert ? Theme.danger : Theme.accent
            // Sound draws its own icon, lit by the volume (ADR 0269).
            opacity: win.kind === "sound" ? 0 : 1
        }
        SoundIcon {
            anchors.fill: ic
            visible: win.kind === "sound"
            volume: win.vol
            muted: win.muted || win.vol === 0
            size: 20
            color: win.alert ? Theme.danger : Theme.accent
        }
        Label {
            anchors.left: ic.right
            anchors.leftMargin: 12
            anchors.right: val.left
            anchors.rightMargin: 12
            anchors.verticalCenter: ic.verticalCenter
            text: win.title
            strong: true
        }
        Label {
            id: val
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: ic.verticalCenter
            text: win.value
            font.family: Theme.font
            font.features: { "tnum": 1 }
            color: win.alert ? Theme.danger : Theme.text
        }
        // The level: a hairline track and a saffron line on it.
        Rectangle {
            id: track
            visible: win.level >= 0
            x: 16
            width: parent.width - 32
            y: parent.height - 16
            height: 2
            color: Theme.raised
            Rectangle {
                height: parent.height
                width: parent.width * Math.max(0, win.level)
                color: win.alert ? Theme.muted : Theme.accent
                Behavior on width { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
            }
        }
    }
}
