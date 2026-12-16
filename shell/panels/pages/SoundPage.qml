import QtQuick
import QtQuick.Layouts
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// Sound: output and input volume, and which device plays. M mutes.
FocusScope {
    id: root
    property Item first: root.sink ? out : null
    implicitHeight: col.implicitHeight

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var source: Pipewire.defaultAudioSource
    readonly property var sinks: Pipewire.nodes.values.filter(n => n.isSink && !n.isStream && n.audio)
    readonly property var sources: Pipewire.nodes.values.filter(n => !n.isSink && !n.isStream && n.audio)
    PwObjectTracker { objects: [root.sink, root.source].concat(root.sinks) }

    function nameOf(n) { return n.nickname || n.description || n.name; }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Sound"; onBack: Ui.back() }

        Label {
            Layout.fillWidth: true
            visible: root.sink === null && root.source === null
            text: "No sound device found."
            color: Theme.muted
        }

        SectionTitle { Layout.fillWidth: true; visible: root.sink !== null; text: "Output"; note: root.sink ? root.nameOf(root.sink) : "" }
        SliderRow {
            id: out
            Layout.fillWidth: true
            visible: root.sink !== null && root.sink.audio !== null
            label: "Output volume"
            icon: root.sink && root.sink.audio && root.sink.audio.muted ? "volume-x" : "volume"
            value: root.sink && root.sink.audio ? root.sink.audio.volume * 100 : 0
            dim: root.sink !== null && root.sink.audio !== null && root.sink.audio.muted
            onMoved: v => { root.sink.audio.muted = false; root.sink.audio.volume = v / 100; }
            onIconClicked: root.sink.audio.muted = !root.sink.audio.muted
        }
        Repeater {
            model: root.sinks.length > 1 ? root.sinks : []
            ListRow {
                required property var modelData
                Layout.fillWidth: true
                title: root.nameOf(modelData)
                current: root.sink !== null && modelData.id === root.sink.id
                trailingIcon: current ? "check" : ""
                leading: Component { Icon { name: (modelData.description || "").toLowerCase().indexOf("head") >= 0 ? "headphones" : "speaker"; color: Theme.subtext } }
                onActivated: Pipewire.preferredDefaultAudioSink = modelData
            }
        }

        SectionTitle { Layout.fillWidth: true; visible: root.source !== null; text: "Input"; note: root.source ? root.nameOf(root.source) : "" }
        SliderRow {
            Layout.fillWidth: true
            visible: root.source !== null && root.source.audio !== null
            label: "Input volume"
            icon: "mic"
            value: root.source && root.source.audio ? root.source.audio.volume * 100 : 0
            dim: root.source !== null && root.source.audio !== null && root.source.audio.muted
            onMoved: v => { root.source.audio.muted = false; root.source.audio.volume = v / 100; }
            onIconClicked: root.source.audio.muted = !root.source.audio.muted
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["←→", "Volume"], ["M", "Mute"], ["Enter", "Use device"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
