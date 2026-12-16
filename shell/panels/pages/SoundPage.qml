import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// Sound as a mixer (ADR 0198): the speakers, the microphone and every app
// playing, each a column of square steps. Left and Right pick a column,
// Up and Down set it (Shift by 1), 1 to 9 and 0 jump to 10 to 100 percent,
// M mutes. The speakers and each app go up to 150 percent, past a line at
// 100. Below, which device plays and which listens: Tab, then Enter.
FocusScope {
    id: root
    property Item first: mixer.count > 0 ? mixer.itemAt(0) : null
    // The columns arrive a moment after the page opens and are made again
    // when an app starts or stops: the column last chosen keeps the keyboard.
    property int at: 0
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent) if (p === row) return true;
        return false;
    }
    implicitHeight: col.implicitHeight

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var source: Pipewire.defaultAudioSource
    readonly property var sinks: Pipewire.nodes.values.filter(n => n.isSink && !n.isStream && n.audio)
    readonly property var sources: Pipewire.nodes.values.filter(n => !n.isSink && !n.isStream && n.audio)
    // Apps playing now: playback streams (a stream is a sink of the app's
    // sound; recording streams are not shown).
    readonly property var apps: Pipewire.nodes.values.filter(n => n.isStream && n.isSink && n.audio)
    PwObjectTracker { objects: [root.sink, root.source].concat(root.sinks, root.sources, root.apps) }

    function nameOf(n) { return n.nickname || n.description || n.name; }
    function appName(n) {
        const p = n.properties || {};
        return p["application.name"] || n.description || n.name;
    }
    // The columns, in order: [node, title, icon].
    readonly property var channels: {
        const out = [];
        if (root.sink && root.sink.audio) out.push([root.sink, "Speakers", "volume", 150]);
        if (root.source && root.source.audio) out.push([root.source, "Microphone", "mic", 100]);
        for (const a of root.apps) out.push([a, root.appName(a), "music", 150]);
        return out;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Sound"; onBack: Ui.back() }

        Label {
            Layout.fillWidth: true
            visible: root.channels.length === 0
            text: "No sound device found."
            color: Theme.muted
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: root.channels.length > 0
            text: "Mixer"
            note: root.apps.length === 0 ? "No app is playing" : (root.apps.length + (root.apps.length === 1 ? " app playing" : " apps playing"))
        }
        Flickable {
            Layout.fillWidth: true
            visible: root.channels.length > 0
            implicitHeight: row.implicitHeight
            contentWidth: row.implicitWidth
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            Row {
                id: row
                spacing: 8
                Repeater {
                    id: mixer
                    model: root.channels
                    onItemAdded: (index, item) => {
                        if (index === Math.min(root.at, root.channels.length - 1)) Qt.callLater(() => { if (item && !root.focusInside()) item.forceActiveFocus(); });
                    }
                    MixerColumn {
                        required property var modelData
                        required property int index
                        readonly property var node: modelData[0]
                        title: modelData[1]
                        icon: modelData[2]
                        max: modelData[3]
                        value: node.audio ? node.audio.volume * 100 : 0
                        muted: node.audio ? node.audio.muted : false
                        onMoved: v => { node.audio.muted = false; node.audio.volume = v / 100; }
                        onMuteToggled: node.audio.muted = !node.audio.muted
                        onActiveFocusChanged: if (activeFocus) root.at = index
                        KeyNavigation.right: index + 1 < mixer.count ? mixer.itemAt(index + 1) : null
                        KeyNavigation.left: index > 0 ? mixer.itemAt(index - 1) : null
                        KeyNavigation.tab: devices.count > 0 ? devices.itemAt(0) : null
                    }
                }
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: root.sinks.length + root.sources.length > 2
            text: "Devices"
            note: root.sink ? "Playing on " + root.nameOf(root.sink) : ""
        }
        Repeater {
            id: devices
            // Only when there is a choice: more than one speaker or microphone.
            model: root.sinks.length + root.sources.length > 2 ? root.sinks.concat(root.sources) : []
            ListRow {
                required property var modelData
                Layout.fillWidth: true
                readonly property bool out: modelData.isSink
                title: root.nameOf(modelData)
                detail: out ? "Output" : "Input"
                current: out ? (root.sink !== null && modelData.id === root.sink.id) : (root.source !== null && modelData.id === root.source.id)
                trailingIcon: current ? "check" : ""
                leading: Component { Icon { name: out ? ((modelData.description || "").toLowerCase().indexOf("head") >= 0 ? "headphones" : "speaker") : "mic"; color: Theme.subtext } }
                onActivated: {
                    if (out) Pipewire.preferredDefaultAudioSink = modelData;
                    else Pipewire.preferredDefaultAudioSource = modelData;
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["←→", "Channel"], ["↑↓", "Level"], ["0–9", "Jump"], ["M", "Mute"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
