import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell.Services.Pipewire
import qs.services
import qs.components

// Sound (ADR 0198), plain: one row per sound, its name and level over a
// clear bar. The speakers and the microphone first, then each app playing.
// Up and Down pick a row, Left and Right set it (Shift by 1), 1 to 9 and 0
// jump, M mutes. The speakers and apps go to 150 percent past a mark at
// 100. Which device plays shows only when there is a choice.
FocusScope {
    id: root
    property Item first: rows.count > 0 ? rows.itemAt(0) : null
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
    // The device's own name after the row's, unless it says the same.
    function quiet(title, n) {
        const d = root.nameOf(n);
        return d.toLowerCase() === title.toLowerCase() ? "" : d;
    }
    // The rows, in order: [node, title, icon, max, detail].
    readonly property var channels: {
        const out = [];
        if (root.sink && root.sink.audio) out.push([root.sink, "Speakers", "volume", 150, root.quiet("Speakers", root.sink)]);
        if (root.source && root.source.audio) out.push([root.source, "Microphone", "mic", 100, root.quiet("Microphone", root.source)]);
        for (const a of root.apps) out.push([a, root.appName(a), "music", 150, ""]);
        return out;
    }
    readonly property int devicesShown: root.channels.length - root.apps.length

    // The rows are made again when an app starts or stops: the row last
    // chosen keeps the keyboard.
    property int at: 0
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent) if (p === col) return true;
        return false;
    }
    // ADR 0200: the keyboard never falls off the panel. When the focused
    // row is made again (a level change can do it) the same row takes it.
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root) Qt.callLater(() => {
                const it = rows.itemAt(Math.min(root.at, rows.count - 1));
                if (it && !root.focusInside()) it.forceActiveFocus();
            });
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; Layout.bottomMargin: 6; title: "Sound"; onBack: Ui.back() }

        Label {
            Layout.fillWidth: true
            visible: root.channels.length === 0
            text: "No sound device found."
            color: Theme.muted
        }

        Repeater {
            id: rows
            model: root.channels
            onItemAdded: (index, item) => {
                if (index === Math.min(root.at, root.channels.length - 1)) Qt.callLater(() => { if (item && !root.focusInside()) item.forceActiveFocus(); });
            }
            VolumeRow {
                required property var modelData
                required property int index
                readonly property var node: modelData[0]
                Layout.fillWidth: true
                // A small gap before the apps.
                Layout.topMargin: index === root.devicesShown && index > 0 ? 10 : 0
                title: modelData[1]
                icon: modelData[2]
                max: modelData[3]
                detail: modelData[4]
                value: node.audio ? node.audio.volume * 100 : 0
                muted: node.audio ? node.audio.muted : false
                onMoved: v => { node.audio.muted = false; node.audio.volume = v / 100; }
                onMuteToggled: node.audio.muted = !node.audio.muted
                onActiveFocusChanged: if (activeFocus) root.at = index
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: root.sinks.length + root.sources.length > 2
            text: "Play and listen on"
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
                // In use: a check, no filled band (kept plain on purpose).
                readonly property bool inUse: out ? (root.sink !== null && modelData.id === root.sink.id) : (root.source !== null && modelData.id === root.source.id)
                trailingIcon: inUse ? "check" : ""
                leading: Component { Icon { name: out ? ((modelData.description || "").toLowerCase().indexOf("head") >= 0 ? "headphones" : "speaker") : "mic"; color: Theme.subtext } }
                onActivated: {
                    if (out) Pipewire.preferredDefaultAudioSink = modelData;
                    else Pipewire.preferredDefaultAudioSource = modelData;
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: [["↑↓", "Choose"], ["←→", "Level"], ["M", "Mute"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
