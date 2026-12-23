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
// ADR 0288: only what a person needs, and alive. The level, large, with
// the switch that mutes all sound beside it; under it the sound itself as
// a wave of the last few seconds; the devices as pills when there is a
// choice; then one slider per sound. No title from the bar, no summary
// line, no key hints; the keys work as before.
// ADR 0293: the apps, each once, alive; the wave is the microphone test's
// alone (T anywhere in the panel), and the output is not measured.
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

    // The microphone's only while testing: measuring it listens to it, and
    // the shell never listens unasked.
    property bool micTest: false
    PwNodePeakMonitor { id: micPeak; node: root.source; enabled: root.micTest && root.source !== null }
    Timer { id: micTestEnd; interval: 10000; onTriggered: root.micTest = false }
    function testMic() {
        if (!root.micTest && (root.source === null || !root.source.audio)) return;
        root.micTest = !root.micTest;
        if (root.micTest) { root.wave = []; micTestEnd.restart(); } else micTestEnd.stop();
    }
    // ADR 0293 (Saman, 23:08): the wave is the microphone test's alone.
    // The output is no longer measured; T, anywhere in the panel, starts
    // the test, and your voice draws the last two seconds as a wave, every
    // 50 ms, for ten seconds (T again stops it).
    readonly property int waveBars: 40
    property var wave: []
    onSourceChanged: root.wave = []
    Timer {
        interval: 50
        repeat: true
        running: root.visible && root.micTest
        onTriggered: root.wave = Sound.pushWave(root.wave, root.source && root.source.audio && root.source.audio.muted ? 0 : Sound.waveLevel(micPeak.peak), root.waveBars)
    }
    Keys.onPressed: event => {
        if (event.key === Qt.Key_T && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) { root.testMic(); event.accepted = true; }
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
    // ADR 0293: the apps, each once. Every playback stream of one program
    // (two Chromium tabs, a game's music and its effects) is one app with
    // one slider; what each plays is said once, the rest as "+1".
    // #347 review: the rows are made again only when the apps themselves
    // change, or the panel opens, never when one is muted or moved: a row
    // being dragged is never made again under the hand. So a muted app
    // moves after the others the next time the panel opens or an app
    // starts or stops. (Read here once, not bound: no row follows `muted`.)
    property var appGroups: []
    function regroup() {
        const list = root.apps;
        root.appGroups = Sound.groupApps(list.map(a => {
            const p = a.properties || {};
            return { key: Sound.appKey(p, a.name), name: root.appName(a), icon: p["application.icon-name"] || "", media: p["media.name"] || "", muted: a.audio ? a.audio.muted : false };
        })).map(g => Object.assign(g, { nodes: g.members.map(i => list[i]) }));
    }
    onAppsChanged: root.regroup()
    onVisibleChanged: if (root.visible) root.regroup()
    Component.onCompleted: root.regroup()
    // The rows, in order: [node, title, icon, max, detail, app, kind,
    // nodes, key]; an app's row carries all its streams.
    readonly property var channels: {
        const out = [];
        if (root.sink && root.sink.audio) out.push([root.sink, Sound.outputTitle(root.outKind), Sound.iconOf(root.outKind), 150, "", null, "out", [root.sink], "out"]);
        if (root.source && root.source.audio) out.push([root.source, "Microphone", "mic", 100, root.sources.length > 1 ? root.nameOf(root.source) : "", null, "mic", [root.source], "mic"]);
        for (const g of root.appGroups)
            out.push([g.nodes[0], g.name, "music", 150, Sound.appDetail(g.medias), { app: g.name, icon: g.icon }, "app", g.nodes, "app:" + g.key]);
        return out;
    }
    readonly property int devicesShown: root.channels.length - root.appGroups.length

    // The rows are made again when an app starts or stops: the row last
    // chosen keeps the keyboard.
    property int at: 0
    // ADR 0293: the row chosen, by what it is, so an app keeps the
    // keyboard when muting it moves it down among the muted ones.
    property string atKey: ""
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

        // The title only when there is a way back (ADR 0286).
        PageHeader {
            Layout.fillWidth: true
            visible: showBack
            title: "Sound"
            onBack: Ui.back()
        }

        Label {
            Layout.fillWidth: true
            visible: root.channels.length === 0
            text: "No sound device found."
            color: Theme.muted
        }

        // The level, large; the switch that mutes all sound beside it
        // (Saman, 2026-12-17: off is the output muted, on plays again at
        // the level it had).
        Item {
            id: hero
            Layout.fillWidth: true
            visible: root.sink !== null && root.sink.audio !== null
            readonly property bool muted: root.sink !== null && root.sink.audio !== null && root.sink.audio.muted
            implicitHeight: big.implicitHeight
            Accessible.role: Accessible.StaticText
            Accessible.name: root.sink && root.sink.audio ? root.nameOf(root.sink) + ". " + Sound.summary(root.sink.audio.volume, root.sink.audio.muted, root.appGroups.length) : ""
            Row {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: 3
                Label {
                    id: big
                    text: hero.muted ? "Muted" : (root.sink && root.sink.audio ? Math.round(root.sink.audio.volume * 100) : 0)
                    font.pixelSize: Math.round(40 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    font.features: { "tnum": 1 }
                    color: hero.muted ? Theme.muted : Theme.text
                }
                Label {
                    anchors.baseline: big.baseline
                    visible: !hero.muted
                    text: "%"
                    font.pixelSize: Math.round(18 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    color: Theme.accent
                }
            }
            Toggle {
                id: power
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                label: "Sound"
                on: !hero.muted
                onToggled: if (root.sink && root.sink.audio) root.sink.audio.muted = !root.sink.audio.muted
            }
        }

        // ADR 0293: your voice while the microphone is tested (T): the last
        // seconds as a wave of soft bars, mirrored about the middle, older
        // bars fading back; flat while the microphone is muted. It opens
        // under the level and closes again when the test ends.
        Canvas {
            id: waveCanvas
            Layout.fillWidth: true
            Layout.topMargin: root.micTest ? 6 : 0
            visible: implicitHeight > 0
            implicitHeight: root.micTest ? 44 : 0
            Behavior on implicitHeight { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
            Accessible.role: Accessible.Indicator
            Accessible.name: "Microphone test"
            property var levels: root.wave
            property bool off: root.source !== null && root.source.audio !== null && root.source.audio.muted
            onLevelsChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()
            onPaint: {
                const c = getContext("2d");
                c.reset();
                const n = root.waveBars, gap = 3, bw = Math.max(1, (width - gap * (n - 1)) / n), mid = height / 2;
                const lv = levels.length === n ? levels : Sound.pushWave(levels, 0, n);
                const g = c.createLinearGradient(0, 0, width, 0);
                g.addColorStop(0, Qt.alpha(off ? Theme.muted : Theme.accent, 0.18));
                g.addColorStop(0.75, Qt.alpha(off ? Theme.muted : Theme.accent, 0.75));
                g.addColorStop(1, off ? Theme.muted : Qt.lighter(Theme.accent, 1.22));
                c.fillStyle = g;
                for (let i = 0; i < n; i++) {
                    const h = Math.max(bw, (off ? 0 : lv[i]) * (height - 2));
                    const x = i * (bw + gap), y = mid - h / 2, r = Math.min(bw / 2, h / 2);
                    c.beginPath();
                    c.moveTo(x + r, y);
                    c.arcTo(x + bw, y, x + bw, y + h, r);
                    c.arcTo(x + bw, y + h, x, y + h, r);
                    c.arcTo(x, y + h, x, y, r);
                    c.arcTo(x, y, x + bw, y, r);
                    c.closePath();
                    c.fill();
                }
            }
        }

        // Who listens to the microphone, said plainly.
        Label {
            Layout.fillWidth: true
            visible: root.micLine !== ""
            text: "● " + root.micLine
            small: true
            elide: Text.ElideRight
            color: Theme.warning
        }

        // ADR 0290: a hairline between the panel's parts.
        Hairline {
            Layout.topMargin: 12
            Layout.bottomMargin: 6
            visible: hero.visible
        }
        // Where to play, and to listen: chips, only when there is a choice.
        DeviceChips {
            Layout.fillWidth: true
            Layout.topMargin: 6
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
                const mine = root.atKey !== "" ? item.key === root.atKey : index === Math.min(root.at, root.channels.length - 1);
                if (mine) Qt.callLater(() => { if (item && !root.focusInside()) item.forceActiveFocus(); });
            }
            VolumeRow {
                id: vrow
                required property var modelData
                required property int index
                readonly property var node: modelData[0]
                readonly property string kind: modelData[6]
                readonly property var nodes: modelData[7]
                readonly property string key: modelData[8]
                // ADR 0293: an app's streams move and mute together.
                readonly property bool allMuted: nodes.every(n => !n.audio || n.audio.muted)
                Layout.fillWidth: true
                // ADR 0293: a hairline parts the apps from the devices.
                Layout.topMargin: index === root.devicesShown && index > 0 ? 22 : (index === 0 ? 6 : 0)
                title: modelData[1]
                icon: modelData[2]
                max: modelData[3]
                // What an app plays is read live, so a new song shows at once.
                detail: kind === "mic" && root.micTest ? "Say something" : (kind === "app" ? Sound.appDetail(Sound.uniqueTexts(nodes.map(n => (n.properties || {})["media.name"]))) : modelData[4])
                app: modelData[5]
                value: kind === "app" ? Sound.groupLevel(nodes.map(n => n.audio ? n.audio.volume : 0)) * 100 : (node.audio ? node.audio.volume * 100 : 0)
                muted: kind === "app" ? allMuted : (node.audio ? node.audio.muted : false)
                // A muted app steps back.
                opacity: kind === "app" && muted ? 0.55 : 1
                onMoved: v => {
                    for (const n of nodes) if (n.audio) { n.audio.muted = false; n.audio.volume = v / 100; }
                }
                onMuteToggled: {
                    const m = !vrow.allMuted;
                    for (const n of nodes) if (n.audio) n.audio.muted = m;
                }
                onActiveFocusChanged: if (activeFocus) { root.at = index; root.atKey = key; }

                Hairline {
                    visible: vrow.index === root.devicesShown && vrow.index > 0
                    x: 0
                    y: -14
                    width: vrow.width
                }

                // ADR 0293: each app's own sound, live, as a glow that
                // breathes under its slider: a glance says which app is
                // making the sound. Measured only while the panel is open.
                Repeater {
                    id: monitors
                    model: vrow.kind === "app" ? vrow.nodes : []
                    Item {
                        required property var modelData
                        readonly property real level: mon.peak
                        PwNodePeakMonitor { id: mon; node: modelData; enabled: root.visible && !vrow.allMuted }
                    }
                }
                Timer {
                    interval: 50
                    repeat: true
                    running: vrow.kind === "app" && root.visible
                    onTriggered: {
                        let p = 0;
                        for (let i = 0; i < monitors.count; i++) {
                            const m = monitors.itemAt(i);
                            if (m && m.level > p) p = m.level;
                        }
                        vrow.pulse = Sound.pulseStep(vrow.pulse, vrow.allMuted ? 0 : Sound.waveLevel(p), Theme.reducedMotion);
                    }
                }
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
        // ADR 0288: the chips say it with their icons; the label is for a
        // screen reader.
        Accessible.role: Accessible.List
        Accessible.name: chips.label
        implicitHeight: flow.implicitHeight
        Flow {
            id: flow
            anchors.top: parent.top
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
                    width: Math.min(flow.width, cic.width + cname.implicitWidth + 34)
                    height: 32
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
                    // The one in use is the panels' accent pill (ADR 0286).
                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusSmall
                        color: chip.selected ? Theme.accentSoft : hov.hovered ? Qt.alpha(Theme.raised, 0.9) : Qt.alpha(Theme.raised, 0.45)
                        border.color: chip.selected && !chip.inUse ? Theme.accent : Qt.alpha(Theme.border, 0.9)
                        border.width: 1
                        Behavior on color { ColorAnimation { duration: Theme.motion } }
                    }
                    Rectangle {
                        anchors.fill: parent
                        visible: chip.inUse
                        radius: Theme.radiusSmall
                        gradient: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0; color: Theme.accent }
                            GradientStop { position: 1; color: Qt.lighter(Theme.accent, 1.22) }
                        }
                    }
                    // Review of #342: the pill in use hides the focus fill, so
                    // the keyboard's place is a ring just outside it, drawn
                    // above everything, in the accent.
                    Rectangle {
                        id: focusRing
                        anchors.fill: parent
                        anchors.margins: -3
                        z: 2
                        visible: chip.selected && chip.inUse
                        radius: Theme.radiusSmall + 3
                        color: "transparent"
                        border.color: Theme.accent
                        border.width: 2
                    }
                    HoverHandler { id: hov }
                    Icon {
                        id: cic
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        name: Sound.iconOf(Sound.kindOf(chip.modelData.properties, chip.modelData.description, chip.modelData.isSink))
                        size: 14
                        color: chip.inUse ? Theme.base : chip.selected ? Theme.accent : Theme.subtext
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
                        strong: chip.inUse
                        color: chip.inUse ? Theme.base : chip.selected ? Theme.text : Theme.subtext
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
