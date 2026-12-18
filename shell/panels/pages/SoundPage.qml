import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell.Services.Pipewire
import qs.services
import qs.components
import "../../services/Sound.js" as Sound

// Sound (ADR 0198, ADR 0213). A switch by the title mutes all sound. The
// answer first: where the sound plays, in
// large type, and under it the level and how many apps play, or Muted.
// When an app listens to the microphone, a line says which. The devices to
// play on, and to listen with, are chips under it when there is a choice;
// Enter or a click moves the sound there.
// Then one plain row per sound: the output (named for what it is:
// Headphones, Speakers, Display) with its live level as twelve cells, the
// microphone (T tests it: its cells move with your voice for ten
// seconds), and each app playing with its own icon and what it plays.
// Up and Down pick a row, Left and Right set it (Shift by 1), 1 to 9 and 0
// jump, M mutes. The output and apps go to 150 percent past a mark at 100.
FocusScope {
    id: root
    property Item first: rows.count > 0 ? rows.itemAt(0) : null
    implicitHeight: col.implicitHeight

    readonly property var sink: Pipewire.defaultAudioSink
    readonly property var source: Pipewire.defaultAudioSource
    readonly property var sinks: Pipewire.nodes.values.filter(n => n.isSink && !n.isStream && n.audio)
    readonly property var sources: Pipewire.nodes.values.filter(n => !n.isSink && !n.isStream && n.audio && !(n.name || "").endsWith(".monitor"))
    // Apps playing now: playback streams (a stream is a sink of the app's
    // sound; recording streams are not shown as rows).
    readonly property var apps: Pipewire.nodes.values.filter(n => n.isStream && n.isSink && n.audio)
    PwObjectTracker { objects: [root.sink, root.source].concat(root.sinks, root.sources, root.apps) }

    readonly property string outKind: root.sink ? Sound.kindOf(root.sink.properties, root.sink.description, true) : "speaker"

    // The output's live level, while the panel is open.
    PwNodePeakMonitor { id: outPeak; node: root.sink; enabled: root.sink !== null && root.visible }
    // The microphone's only while testing: measuring it listens to it, and
    // the shell never listens unasked.
    property bool micTest: false
    PwNodePeakMonitor { id: micPeak; node: root.source; enabled: root.micTest && root.source !== null }
    Timer { id: micTestEnd; interval: 10000; onTriggered: root.micTest = false }
    function testMic() {
        root.micTest = !root.micTest;
        if (root.micTest) micTestEnd.restart(); else micTestEnd.stop();
    }

    // Who listens to the microphone (the shell's own test is not an app).
    PwNodeLinkTracker { id: listeners; node: root.source }
    readonly property string micLine: Sound.micUsers(listeners.linkGroups
        .map(g => g.target ? root.appName(g.target) : "")
        .filter(n => !(root.micTest && /quickshell/i.test(n))))

    function nameOf(n) { return Sound.shortName(n.description || n.nickname || n.name); }
    function appName(n) {
        const p = n.properties || {};
        return p["application.name"] || n.description || n.name;
    }
    // The rows, in order: [node, title, icon, max, detail, app, kind].
    readonly property var channels: {
        const out = [];
        if (root.sink && root.sink.audio) out.push([root.sink, Sound.outputTitle(root.outKind), Sound.iconOf(root.outKind), 150, "", null, "out"]);
        if (root.source && root.source.audio) out.push([root.source, "Microphone", "mic", 100, root.sources.length > 1 ? root.nameOf(root.source) : "", null, "mic"]);
        for (const a of root.apps) {
            const p = a.properties || {};
            out.push([a, root.appName(a), "music", 150, p["media.name"] || "", { app: root.appName(a), icon: p["application.icon-name"] || "" }, "app"]);
        }
        return out;
    }
    readonly property int devicesShown: root.channels.length - root.apps.length

    // The rows are made again when an app starts or stops: the row last
    // chosen keeps the keyboard.
    property int at: 0
    readonly property string atKind: root.at < root.channels.length ? root.channels[root.at][6] : ""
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

        // The switch mutes all sound at once (Saman, 2026-12-17): off is
        // the output muted, on plays again at the level it had.
        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            title: "Sound"
            onBack: Ui.back()
            Toggle {
                id: power
                label: "Sound"
                visible: root.sink !== null && root.sink.audio !== null
                on: root.sink !== null && root.sink.audio !== null && !root.sink.audio.muted
                onToggled: if (root.sink && root.sink.audio) root.sink.audio.muted = !root.sink.audio.muted
            }
        }

        Label {
            Layout.fillWidth: true
            visible: root.channels.length === 0
            text: "No sound device found."
            color: Theme.muted
        }

        // The answer first: where the sound plays.
        ColumnLayout {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: root.sink !== null
            spacing: 2
            Label {
                Layout.fillWidth: true
                text: root.sink ? root.nameOf(root.sink) : ""
                elide: Text.ElideRight
                font.pixelSize: Math.round(22 * Appearance.textScale)
                font.weight: Font.DemiBold
                color: root.sink && root.sink.audio && root.sink.audio.muted ? Theme.subtext : Theme.text
            }
            Label {
                Layout.fillWidth: true
                text: root.sink && root.sink.audio ? Sound.summary(root.sink.audio.volume, root.sink.audio.muted, root.apps.length) : ""
                small: true
                font.features: { "tnum": 1 }
                color: root.sink && root.sink.audio && root.sink.audio.muted ? Theme.warning : Theme.muted
            }
            Label {
                Layout.fillWidth: true
                visible: root.micLine !== ""
                text: "● " + root.micLine
                small: true
                elide: Text.ElideRight
                color: Theme.warning
            }
        }

        // Where to play, and to listen: chips, only when there is a choice.
        DeviceChips {
            Layout.fillWidth: true
            visible: root.sinks.length > 1
            label: "Plays on"
            nodes: root.sinks
            current: root.sink
            onChosen: n => Pipewire.preferredDefaultAudioSink = n
        }
        DeviceChips {
            Layout.fillWidth: true
            visible: root.sources.length > 1
            label: "Listens with"
            nodes: root.sources
            current: root.source
            onChosen: n => Pipewire.preferredDefaultAudioSource = n
        }

        Repeater {
            id: rows
            model: root.channels
            onItemAdded: (index, item) => {
                if (index === Math.min(root.at, root.channels.length - 1)) Qt.callLater(() => { if (item && !root.focusInside()) item.forceActiveFocus(); });
            }
            VolumeRow {
                id: vrow
                required property var modelData
                required property int index
                readonly property var node: modelData[0]
                readonly property string kind: modelData[6]
                Layout.fillWidth: true
                // A small gap before the apps.
                Layout.topMargin: index === root.devicesShown && index > 0 ? 10 : (index === 0 ? 6 : 0)
                title: modelData[1]
                icon: modelData[2]
                max: modelData[3]
                detail: kind === "mic" && root.micTest ? "Say something" : modelData[4]
                app: modelData[5]
                peak: kind === "out" ? outPeak.peak : kind === "mic" && root.micTest ? micPeak.peak : -1
                value: node.audio ? node.audio.volume * 100 : 0
                muted: node.audio ? node.audio.muted : false
                onMoved: v => { node.audio.muted = false; node.audio.volume = v / 100; }
                onMuteToggled: node.audio.muted = !node.audio.muted
                onActiveFocusChanged: if (activeFocus) root.at = index
                Keys.onPressed: event => {
                    if (event.key === Qt.Key_T && vrow.kind === "mic") { root.testMic(); event.accepted = true; }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: {
                const h = [["↑↓", "Choose"], ["←→", "Level"], ["M", "Mute"]];
                if (root.atKind === "mic") h.push(["T", root.micTest ? "Stop test" : "Test"]);
                h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
                return h;
            }
        }
    }

    // A choice of device as a row of chips: its kind's icon and its short
    // name; the one in use takes the accent edge. Left and Right walk the
    // chips, Enter or a click moves the sound there.
    component DeviceChips: Item {
        id: chips
        property string label: ""
        property var nodes: []
        property var current: null
        signal chosen(var node)
        implicitHeight: lbl.implicitHeight + 4 + flow.implicitHeight
        Label {
            id: lbl
            text: chips.label
            small: true
            color: Theme.muted
        }
        Flow {
            id: flow
            anchors.top: lbl.bottom
            anchors.topMargin: 4
            width: parent.width
            spacing: 6
            Repeater {
                model: chips.nodes
                FocusScope {
                    id: chip
                    required property var modelData
                    readonly property bool inUse: chips.current !== null && modelData.id === chips.current.id
                    readonly property bool selected: activeFocus
                    activeFocusOnTab: true
                    width: Math.min(flow.width, cic.width + cname.implicitWidth + 30)
                    height: 30
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: root.nameOf(modelData)
                    Accessible.checked: inUse
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) { chips.chosen(modelData); event.accepted = true; }
                        else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right) {
                            const next = chip.nextItemInFocusChain(event.key === Qt.Key_Right);
                            if (next && next.parent === chip.parent) next.forceActiveFocus();
                            event.accepted = true;
                        }
                    }
                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusControl
                        color: chip.selected ? Theme.raised : hov.hovered ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                        border.color: chip.inUse ? Theme.accent : Theme.border
                        border.width: Theme.borderWidth
                        Behavior on color { ColorAnimation { duration: Theme.motion } }
                    }
                    HoverHandler { id: hov }
                    Icon {
                        id: cic
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        name: Sound.iconOf(Sound.kindOf(chip.modelData.properties, chip.modelData.description, chip.modelData.isSink))
                        size: 14
                        color: chip.inUse || chip.selected ? Theme.accent : Theme.subtext
                    }
                    Label {
                        id: cname
                        anchors.left: cic.right
                        anchors.leftMargin: 8
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideRight
                        text: root.nameOf(chip.modelData)
                        small: true
                        color: chip.inUse ? Theme.text : Theme.subtext
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { chip.forceActiveFocus(); chips.chosen(chip.modelData); }
                    }
                }
            }
        }
    }
}
