import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.components

// Monitors (ADR 0189): resolution, refresh rate and scale for each screen.
// Only what the screen can show is offered: its own modes, and for a mode
// only the scales that keep whole pixels (`simurvan monitors list`).
// Apply tries the change: it is put back by itself after 15 s unless Keep
// (Enter) comes first, by `simurvan monitors revert`, a process of its own
// that a closed panel or a dead shell does not stop. Keep writes it to the
// panel's own block of the user's monitors.lua; nobody edits a file.
FocusScope {
    id: root
    property Item first: screens.length > 1 ? screenPick : resList.first
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 460
    // Inside the Display panel (ADR 0192): no header of its own.
    property bool embedded: false

    QtObject { id: resList; property Item first: null }
    property var screens: []
    property bool loading: true
    property string error: ""
    property string chosenScreen: ""
    readonly property var cur: screens.find(s => s.name === chosenScreen) || screens[0] || null

    // The choice, before Apply: size, rate, scale (1/120 steps).
    property string size: ""
    property real refresh: 0
    property int step: 120
    // A change being tried, and the seconds left before it is put back.
    property bool trying: false
    property int secondsLeft: 0

    readonly property var sizes: {
        if (!cur) return [];
        const out = [];
        for (const m of cur.modes) {
            const k = m.width + "x" + m.height;
            if (out.indexOf(k) < 0) out.push(k);
        }
        return out;
    }
    readonly property var rates: cur ? cur.modes.filter(m => m.width + "x" + m.height === size) : []
    readonly property var mode: rates.find(m => Math.abs(m.refresh - refresh) < 0.01) || rates[0] || null
    readonly property bool changed: cur !== null && mode !== null
        && (mode.width !== cur.width || mode.height !== cur.height
            || Math.abs(mode.refresh - cur.refresh) >= 0.01 || step !== cur.scale)

    function scaleText(s) { return String(Math.round(s / 120 * 1000) / 1000) + "×"; }
    function logical(m, s) { return Math.round(m.width * 120 / s) + " × " + Math.round(m.height * 120 / s); }
    function pick(s) {
        root.chosenScreen = s.name;
        root.size = s.width + "x" + s.height;
        root.refresh = s.refresh;
        root.step = s.scale;
    }
    function reload() {
        root.loading = true;
        lister.running = true;
    }
    function apply() {
        if (!root.changed || root.trying) return;
        tryer.command = ["simurvan", "monitors", "try", root.cur.name,
            "--mode", root.mode.width + "x" + root.mode.height + "@" + root.mode.refresh,
            "--scale", String(root.step / 120)];
        tryer.running = true;
    }
    function keep() {
        if (!root.trying) return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "keep"]);
        Qt.callLater(reload);
    }
    function revert() {
        if (!root.trying) return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "revert"]);
        revertDone.restart();
    }

    Component.onCompleted: reload()

    Process {
        id: lister
        command: ["simurvan", "monitors", "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.screens = JSON.parse(text);
                    root.error = "";
                } catch (e) {
                    root.screens = [];
                    root.error = "The screens could not be read.";
                }
                root.loading = false;
                const s = root.screens.find(x => x.name === root.chosenScreen) || root.screens[0];
                if (s) root.pick(s);
            }
        }
        onExited: code => { if (code !== 0) { root.loading = false; root.error = "The screens could not be read."; } }
    }
    Process {
        id: tryer
        stderr: StdioCollector { id: tryErr }
        onExited: code => {
            if (code === 0) {
                root.trying = true;
                root.secondsLeft = 15;
                countdown.restart();
                root.error = "";
            } else {
                root.error = tryErr.text.replace(/^error: /, "").trim() || "That change could not be made.";
            }
        }
    }
    Timer {
        id: countdown
        interval: 1000
        repeat: true
        onTriggered: {
            root.secondsLeft -= 1;
            if (root.secondsLeft <= 0) {
                stop();
                root.trying = false;   // the revert process put it back
                revertDone.restart();
            }
        }
    }
    Timer { id: revertDone; interval: 800; onTriggered: root.reload() }

    Keys.onPressed: event => {
        if (root.trying && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) { keep(); event.accepted = true; }
        else if (root.trying && event.key === Qt.Key_Escape) { revert(); event.accepted = true; }
        else if (!root.trying && event.key === Qt.Key_A && root.changed) { apply(); event.accepted = true; }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 10

        PageHeader { Layout.fillWidth: true; visible: !root.embedded; title: "Monitors"; onBack: Ui.back() }

        Label {
            Layout.fillWidth: true
            visible: root.error !== ""
            text: root.error
            color: Theme.danger
            wrapMode: Text.WordWrap
        }

        // The screens as they are laid out, to scale; the chosen one lit.
        Rectangle {
            id: screenPick
            Layout.fillWidth: true
            implicitHeight: 120
            visible: root.screens.length > 0
            color: Theme.base
            border.color: activeFocus ? Theme.accent : Theme.border
            border.width: Theme.borderWidth
            activeFocusOnTab: root.screens.length > 1
            Accessible.role: Accessible.List
            Accessible.name: "Screens"
            Keys.onPressed: event => {
                const i = root.screens.indexOf(root.cur);
                if ((event.key === Qt.Key_Left || event.key === Qt.Key_H) && i > 0) root.pick(root.screens[i - 1]);
                else if ((event.key === Qt.Key_Right || event.key === Qt.Key_L) && i < root.screens.length - 1) root.pick(root.screens[i + 1]);
                else return;
                event.accepted = true;
            }
            readonly property var box: {
                let x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
                for (const s of root.screens) {
                    const w = s.width * 120 / s.scale, h = s.height * 120 / s.scale;
                    x0 = Math.min(x0, s.x); y0 = Math.min(y0, s.y);
                    x1 = Math.max(x1, s.x + w); y1 = Math.max(y1, s.y + h);
                }
                return { x: x0, y: y0, w: Math.max(1, x1 - x0), h: Math.max(1, y1 - y0) };
            }
            readonly property real k: Math.min((width - 40) / box.w, (height - 28) / box.h)
            Repeater {
                model: root.screens
                Rectangle {
                    required property var modelData
                    readonly property bool chosen: root.cur && root.cur.name === modelData.name
                    x: (screenPick.width - screenPick.box.w * screenPick.k) / 2 + (modelData.x - screenPick.box.x) * screenPick.k
                    y: (screenPick.height - screenPick.box.h * screenPick.k) / 2 + (modelData.y - screenPick.box.y) * screenPick.k
                    width: modelData.width * 120 / modelData.scale * screenPick.k - 2
                    height: modelData.height * 120 / modelData.scale * screenPick.k - 2
                    radius: Theme.radiusControl
                    color: chosen ? Theme.accentSoft : Theme.raised
                    border.color: chosen ? Theme.accent : Theme.border
                    border.width: chosen ? 2 : Theme.borderWidth
                    Column {
                        anchors.centerIn: parent
                        spacing: 1
                        Label { anchors.horizontalCenter: parent.horizontalCenter; text: parent.parent.modelData.name; strong: true; font.pixelSize: 12; color: parent.parent.chosen ? Theme.accent : Theme.text }
                        Label { anchors.horizontalCenter: parent.horizontalCenter; text: parent.parent.modelData.title; font.pixelSize: 10; color: Theme.muted; width: Math.min(implicitWidth, parent.parent.width - 12) }
                    }
                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.pick(parent.modelData) }
                }
            }
        }

        // Resolution: every size the screen offers, largest first.
        SectionTitle {
            Layout.fillWidth: true
            text: "Resolution"
            note: root.cur ? "now " + root.cur.width + " × " + root.cur.height : ""
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 5 * 40
            spacing: 2
            Repeater {
                model: root.sizes
                ListRow {
                    required property string modelData
                    required property int index
                    width: parent ? parent.width : 0
                    implicitHeight: 38
                    title: modelData.replace("x", " × ")
                    detail: index === 0 ? "Native" : ""
                    current: modelData === root.size
                    Component.onCompleted: if (index === 0) resList.first = this
                    onActivated: {
                        root.size = modelData;
                        const r = root.rates;
                        root.refresh = r.length ? r[0].refresh : 0;
                        if (r.length && r[0].scales.indexOf(root.step) < 0) root.step = 120;
                    }
                }
            }
        }

        // Refresh rate, for that size.
        SectionTitle { Layout.fillWidth: true; text: "Refresh rate"; visible: root.rates.length > 1 }
        Segmented {
            Layout.fillWidth: true
            visible: root.rates.length > 1
            label: "Refresh rate"
            options: root.rates.slice(0, 5).map(m => ({ id: String(m.refresh), label: Math.round(m.refresh) + " Hz" }))
            current: root.mode ? String(root.mode.refresh) : ""
            onChosen: id => root.refresh = Number(id)
        }

        // Scale: only the ones this mode shows sharp, each with the space
        // it leaves.
        SectionTitle {
            Layout.fillWidth: true
            text: "Scale"
            note: root.mode ? "workspace " + root.logical(root.mode, root.step) : ""
        }
        Flow {
            Layout.fillWidth: true
            spacing: 6
            Repeater {
                model: root.mode ? root.mode.scales : []
                Rectangle {
                    id: chip
                    required property int modelData
                    readonly property bool chosen: modelData === root.step
                    width: 64
                    height: 34
                    radius: Theme.radiusControl
                    color: chosen ? Theme.accent : (chipMouse.containsMouse ? Theme.raised : Theme.surface)
                    border.color: chosen ? Theme.accent : Theme.border
                    border.width: Theme.borderWidth
                    activeFocusOnTab: true
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: "Scale " + root.scaleText(modelData)
                    Accessible.checked: chosen
                    Keys.onPressed: event => {
                        if (event.key === Qt.Key_Space || event.key === Qt.Key_Return) { root.step = modelData; event.accepted = true; }
                    }
                    Text {
                        anchors.centerIn: parent
                        text: root.scaleText(chip.modelData)
                        font.family: Theme.fontMono
                        font.pixelSize: 13
                        font.weight: chip.chosen ? Font.Bold : Font.Normal
                        color: chip.chosen ? Theme.accentInk : Theme.text
                    }
                    MouseArea { id: chipMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.step = chip.modelData }
                    FocusRing {}
                }
            }
        }

        // Apply, then Keep or put back, with the time left.
        Item { Layout.fillWidth: true; implicitHeight: 4 }
        RowLayout {
            Layout.fillWidth: true
            visible: !root.trying
            spacing: 8
            Label {
                Layout.fillWidth: true
                text: root.changed ? "Tried for 15 seconds first; it goes back by itself unless you keep it." : "This is how the screen is now."
                small: true
                color: Theme.muted
                wrapMode: Text.WordWrap
            }
            Button { text: "Apply"; primary: true; enabled: root.changed; opacity: root.changed ? 1 : 0.4; onClicked: root.apply() }
        }
        Rectangle {
            Layout.fillWidth: true
            visible: root.trying
            implicitHeight: 92
            radius: Theme.radiusControl
            color: Theme.raised
            border.color: Theme.accent
            border.width: Theme.borderWidth
            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 12
                spacing: 8
                Label { Layout.fillWidth: true; text: "Keep this? It goes back in " + root.secondsLeft + " s."; strong: true }
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 3
                    color: Theme.border
                    Rectangle { width: parent.width * root.secondsLeft / 15; height: parent.height; color: Theme.accent
                        Behavior on width { NumberAnimation { duration: 1000 } } }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Item { Layout.fillWidth: true }
                    Button { text: "Go back"; onClicked: root.revert() }
                    Button { text: "Keep"; primary: true; onClicked: root.keep() }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: root.trying ? [["Enter", "Keep"], ["Esc", "Go back"]] : [["←→", "Screen"], ["A", "Apply"], ["Esc", "Close"]]
        }
    }
}
