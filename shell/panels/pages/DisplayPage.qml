import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import qs.services
import qs.components
import "../../services/Display.js" as Display

// Display (ADR 0203, ADR 0214), plain and calm (ADR 0200). The answer
// first: the screen's name, and under it its size, rate, text size and the
// space it leaves; a change waiting says what will change. Then the
// screens to scale when there is more than one, each with its size and
// rate, brightness, night light as a switch, and four rows whose choices
// all show as chips: resolution, refresh rate, text size, rotation. Left
// and Right move the choice; Enter (or A) tries it.
// A change is tried for 15 seconds (`simurvan monitors try`, ADR 0189)
// and goes back by itself unless kept with Enter.
FocusScope {
    id: root
    readonly property int preferredWidth: 460
    property Item first: Status.brightness !== null ? bright : nightRow
    implicitHeight: col.implicitHeight

    // The screens, as `simurvan monitors list` gives them.
    property var screens: []
    property bool loading: true
    property string error: ""
    property string chosenScreen: ""
    readonly property var cur: screens.find(s => s.name === chosenScreen) || screens[0] || null

    // The choice, before it is tried.
    property string size: ""
    property real refresh: 0
    property int step: 120
    property int turn: 0
    property bool trying: false
    property int secondsLeft: 0
    property bool applying: false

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
    readonly property var scales: mode ? mode.scales : []
    readonly property bool changed: cur !== null && mode !== null
        && (mode.width !== cur.width || mode.height !== cur.height
            || Math.abs(mode.refresh - cur.refresh) >= 0.01 || step !== cur.scale || turn !== (cur.transform || 0))

    function scaleText(s) { return String(Math.round(s / 120 * 100) / 100) + "×"; }
    function sizeText(k) { return k.replace("x", " × "); }
    function workspace(m, s) {
        const w = Math.round(m.width * 120 / s), h = Math.round(m.height * 120 / s);
        return root.turn % 2 === 1 ? h + " × " + w : w + " × " + h;
    }

    function pick(s) {
        root.chosenScreen = s.name;
        root.size = s.width + "x" + s.height;
        root.refresh = s.refresh;
        root.step = s.scale;
        root.turn = s.transform || 0;
    }
    function reload() {
        root.loading = true;
        lister.running = true;
    }
    // Stepping keeps the other choices whole: a new size takes its fastest
    // rate and a scale it shows sharp.
    function stepSize(by) {
        const i = root.sizes.indexOf(root.size) + by;
        if (i < 0 || i >= root.sizes.length) return;
        root.size = root.sizes[i];
        const r = root.rates;
        root.refresh = r.length ? r[0].refresh : 0;
        if (r.length && r[0].scales.indexOf(root.step) < 0) root.step = r[0].scales.indexOf(120) >= 0 ? 120 : r[0].scales[0];
    }
    function stepRate(by) {
        const i = root.rates.indexOf(root.mode) + by;
        if (i >= 0 && i < root.rates.length) root.refresh = root.rates[i].refresh;
    }
    function stepScale(by) {
        const i = root.scales.indexOf(root.step) + by;
        if (i >= 0 && i < root.scales.length) root.step = root.scales[i];
    }
    function stepTurn(by) { root.turn = (root.turn + by + 4) % 4; }

    function apply() {
        // While a change is tried, Enter on any row keeps it.
        if (root.trying) { keep(); return; }
        if (!root.changed || root.trying || root.applying) return;
        root.applying = true;
        tryer.command = ["simurvan", "monitors", "try", root.cur.name,
            "--mode", root.mode.width + "x" + root.mode.height + "@" + root.mode.refresh,
            "--scale", String(root.step / 120), "--transform", String(root.turn)];
        tryer.running = true;
    }
    function keep() {
        if (!root.trying) return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "keep"]);
        summary.say("Kept");
        Qt.callLater(reload);
    }
    function revert() {
        if (!root.trying) return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "revert"]);
        summary.say("Put back");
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
            root.applying = false;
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
                summary.say("Put back");
                revertDone.restart();
            }
        }
    }
    Timer { id: revertDone; interval: 800; onTriggered: root.reload() }

    Keys.onPressed: event => {
        if (root.trying && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) { keep(); event.accepted = true; }
        else if (root.trying && event.key === Qt.Key_Escape) { revert(); event.accepted = true; }
        else if (!root.trying && event.key === Qt.Key_A && root.changed) { apply(); event.accepted = true; }
        else if (!root.trying && event.key === Qt.Key_Backspace && root.changed && root.cur) { root.pick(root.cur); event.accepted = true; }
    }

    // ADR 0200: the keyboard never falls off the panel.
    property Item last: null
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root) Qt.callLater(() => {
                const t = root.last && root.last.visible ? root.last : root.first;
                if (t && (root.Window.activeFocusItem === null || root.Window.activeFocusItem === root)) t.forceActiveFocus();
            });
            else if (f !== null && root.isMine(f)) root.last = f;
        }
    }
    function isMine(item) {
        for (let p = item; p; p = p.parent) if (p === col) return true;
        return false;
    }

    // The keys the chosen row takes.
    readonly property var hints: {
        if (root.trying) return [["Enter", "Keep"], ["Esc", "Put back"]];
        const h = [];
        if (map.activeFocus) h.push(["←→", "Screen"]);
        else if (bright.activeFocus) h.push(["←→", "Brightness"]);
        else if (nightRow.activeFocus) h.push(["Enter", Status.nightLight ? "Turn off" : "Turn on"]);
        else if (sizeRow.activeFocus) h.push(["←→", "Resolution"]);
        else if (rateRow.activeFocus) h.push(["←→", "Rate"]);
        else if (scaleRow.activeFocus) h.push(["←→", "Text size"]);
        else if (turnRow.activeFocus) h.push(["←→", "Rotation"]);
        if (root.changed) h.push(["Enter", "Try it"], ["⌫", "Undo"]);
        else h.push(["↑↓", "Choose"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader { Layout.fillWidth: true; Layout.bottomMargin: 6; title: "Display"; onBack: Ui.back() }

        // The answer first: this screen, as it is now (or as it is tried).
        Item {
            id: summary
            Layout.fillWidth: true
            implicitHeight: sumCol.implicitHeight
            visible: root.cur !== null
            property string said: ""
            function say(t) { said = t; sayTimer.restart(); }
            Timer { id: sayTimer; interval: 1800; onTriggered: summary.said = "" }
            Column {
                id: sumCol
                width: parent.width
                spacing: 2
                Label {
                    width: parent.width
                    text: Display.screenTitle(root.cur)
                    elide: Text.ElideRight
                    font.pixelSize: Math.round(22 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    color: Theme.text
                }
                Label {
                    width: parent.width
                    text: summary.said !== "" ? "✓ " + summary.said
                        : !root.cur ? ""
                        : root.changed && root.mode ? Display.changeLine(root.cur.refresh, root.mode.refresh, root.cur.width + "x" + root.cur.height, root.size, root.cur.scale, root.step, root.cur.transform || 0, root.turn) + ". Enter tries it."
                        : Display.summary(root.cur.width, root.cur.height, root.cur.refresh, root.cur.scale, root.cur.transform || 0)
                    small: true
                    wrapMode: Text.WordWrap
                    elide: Text.ElideNone
                    font.features: { "tnum": 1 }
                    color: summary.said !== "" ? Theme.success : root.changed ? Theme.accent : Theme.muted
                }
            }
        }

        // Errors are said plainly, where the eye already is.
        Label {
            Layout.fillWidth: true
            visible: root.error !== ""
            text: root.error
            small: true
            color: Theme.danger
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
        }

        // Trying: the time left, Enter keeps, Esc puts it back.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: root.trying
            implicitHeight: 34
            Label { text: "Keep this? It goes back in " + root.secondsLeft + " s"; color: Theme.text }
            Rectangle {
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 6
                width: parent.width
                height: 4
                color: Theme.border
                Rectangle {
                    width: parent.width * root.secondsLeft / 15
                    height: parent.height
                    color: Theme.accent
                    Behavior on width { NumberAnimation { duration: Theme.reducedMotion ? 0 : 1000 } }
                }
            }
        }

        // The screens as they are laid out, to scale, only when there are
        // two or more. Left and Right choose.
        Item {
            id: map
            Layout.fillWidth: true
            Layout.topMargin: 8
            implicitHeight: 96
            visible: root.screens.length > 1
            activeFocusOnTab: visible
            Accessible.role: Accessible.List
            Accessible.name: "Screens"
            Accessible.description: root.cur ? root.cur.title : ""
            Keys.onPressed: event => {
                const i = root.screens.indexOf(root.cur);
                if ((event.key === Qt.Key_Left || event.key === Qt.Key_H) && i > 0) root.pick(root.screens[i - 1]);
                else if ((event.key === Qt.Key_Right || event.key === Qt.Key_L) && i < root.screens.length - 1) root.pick(root.screens[i + 1]);
                else if (event.key !== Qt.Key_Left && event.key !== Qt.Key_Right) return;
                event.accepted = true;
            }
            Feel { selected: map.activeFocus }
            readonly property var box: {
                let x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
                for (const s of root.screens) {
                    const w = s.width * 120 / s.scale, h = s.height * 120 / s.scale;
                    x0 = Math.min(x0, s.x); y0 = Math.min(y0, s.y);
                    x1 = Math.max(x1, s.x + w); y1 = Math.max(y1, s.y + h);
                }
                return { x: x0, y: y0, w: Math.max(1, x1 - x0), h: Math.max(1, y1 - y0) };
            }
            readonly property real k: Math.min((width - 24) / box.w, (height - 16) / box.h)
            Repeater {
                model: root.screens
                Rectangle {
                    required property var modelData
                    readonly property bool chosen: root.cur && root.cur.name === modelData.name
                    x: (map.width - map.box.w * map.k) / 2 + (modelData.x - map.box.x) * map.k
                    y: (map.height - map.box.h * map.k) / 2 + (modelData.y - map.box.y) * map.k
                    width: modelData.width * 120 / modelData.scale * map.k - 4
                    height: modelData.height * 120 / modelData.scale * map.k - 4
                    color: chosen ? Theme.accentSoft : Theme.surface
                    border.color: chosen ? Theme.accent : Theme.border
                    border.width: chosen ? Theme.windowBorder : Theme.borderWidth
                    Column {
                        anchors.centerIn: parent
                        width: parent.width - 10
                        spacing: 1
                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: Display.screenWord(parent.parent.modelData)
                            small: true
                            color: parent.parent.chosen ? Theme.accent : Theme.subtext
                        }
                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            visible: parent.parent.height > 44
                            text: parent.parent.modelData.width + " × " + parent.parent.modelData.height + " · " + Math.round(parent.parent.modelData.refresh) + " Hz"
                            small: true
                            font.pixelSize: Math.round(10 * Appearance.textScale)
                            font.features: { "tnum": 1 }
                            color: Theme.muted
                        }
                    }
                    MouseArea { anchors.fill: parent; onClicked: { root.pick(parent.modelData); map.forceActiveFocus(); } }
                }
            }
        }

        Item { Layout.fillWidth: true; implicitHeight: 6 }

        // Brightness, where the screen lets the computer set it.
        VolumeRow {
            id: bright
            Layout.fillWidth: true
            visible: Status.brightness !== null
            icon: "sun"
            title: "Brightness"
            value: Status.brightness || 0
            onMoved: v => Status.setBrightness(Math.max(5, v))
        }

        PanelRow {
            id: nightRow
            Layout.fillWidth: true
            icon: "moon"
            title: "Night light"
            detail: "Warm colours"
            value: ""
            // A switch, like every on and off in the panels.
            Toggle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                label: "Night light"
                activeFocusOnTab: false
                on: Status.nightLight
                onToggled: nightRow.activated()
            }
            onActivated: {
                if (root.trying) { root.keep(); return; }
                const on = !Status.nightLight;
                Status.setNightLight(on);
                say(on ? "On" : "Off");
            }
        }

        // The screen's own settings: every choice shows as a chip; the one
        // in use has the accent edge, the one chosen to try is filled.
        // Left and Right move it, Enter tries it.
        ChoiceRow {
            id: sizeRow
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: root.cur !== null
            title: "Resolution"
            note: root.sizes.indexOf(root.size) === 0 ? "Native" : ""
            options: root.sizes.map(k => [k, root.sizeText(k)])
            chosen: root.size
            inUse: root.cur ? root.cur.width + "x" + root.cur.height : ""
            onPicked: v => { root.stepSize(root.sizes.indexOf(v) - root.sizes.indexOf(root.size)); }
        }
        ChoiceRow {
            id: rateRow
            Layout.fillWidth: true
            visible: root.cur !== null
            title: "Refresh rate"
            note: root.mode ? Display.rateWord(root.mode.refresh) : ""
            options: root.rates.map(m => [String(m.refresh), Math.round(m.refresh) + " Hz"])
            chosen: root.mode ? String(root.mode.refresh) : ""
            inUse: root.cur && root.size === root.cur.width + "x" + root.cur.height ? String(root.cur.refresh) : ""
            onPicked: v => { root.refresh = Number(v); }
        }
        ChoiceRow {
            id: scaleRow
            Layout.fillWidth: true
            visible: root.cur !== null
            title: "Text size"
            note: root.mode ? "space of " + root.workspace(root.mode, root.step) : ""
            options: root.scales.map(x => [String(x), root.scaleText(x)])
            chosen: String(root.step)
            inUse: root.cur ? String(root.cur.scale) : ""
            onPicked: v => { root.step = Number(v); }
        }
        ChoiceRow {
            id: turnRow
            Layout.fillWidth: true
            visible: root.cur !== null
            title: "Rotation"
            options: [0, 1, 2, 3].map(t => [String(t), Display.turnShort(t)])
            chosen: String(root.turn)
            inUse: root.cur ? String(root.cur.transform || 0) : ""
            onPicked: v => { root.turn = Number(v); }
        }

        // No screens read: say what is wrong, not an empty panel.
        Label {
            Layout.fillWidth: true
            visible: !root.loading && root.screens.length === 0 && root.error === ""
            text: "No screen answered. Plug it in again, then open this panel."
            color: Theme.subtext
            wrapMode: Text.WordWrap
            elide: Text.ElideNone
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: root.hints
        }
    }

    // One setting with all its choices as chips (ADR 0214). The chip in
    // use has the accent edge; the one chosen to try is filled. Left and
    // Right move the choice (the panel's own stepping rules apply), Enter
    // or a click on the chosen chip tries it.
    component ChoiceRow: FocusScope {
        id: cr
        property string title: ""
        property string note: ""
        property var options: []      // [[value, label]]
        property string chosen: ""
        property string inUse: ""
        readonly property bool selected: activeFocus
        readonly property int at: options.findIndex(o => o[0] === chosen)
        signal picked(string value)
        activeFocusOnTab: true
        implicitHeight: head.implicitHeight + 6 + chips.implicitHeight + 12
        Accessible.role: Accessible.ComboBox
        Accessible.name: title
        Accessible.description: cr.at >= 0 ? cr.options[cr.at][1] : ""
        Accessible.focusable: true
        Keys.onPressed: event => {
            const k = event.key;
            if (k === Qt.Key_Left || k === Qt.Key_H || k === Qt.Key_Right || k === Qt.Key_L) {
                const i = cr.at + ((k === Qt.Key_Left || k === Qt.Key_H) ? -1 : 1);
                if (i >= 0 && i < cr.options.length) cr.picked(cr.options[i][0]);
                event.accepted = true;
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) {
                root.apply(); event.accepted = true;
            }
        }
        Feel { selected: cr.selected; anchors.topMargin: -2; anchors.bottomMargin: 2 }
        Label {
            id: head
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.topMargin: 4
            text: cr.title
            color: cr.selected ? Theme.text : Theme.subtext
        }
        Label {
            anchors.left: head.right
            anchors.leftMargin: 8
            anchors.right: parent.right
            anchors.baseline: head.baseline
            text: cr.note
            small: true
            font.features: { "tnum": 1 }
            color: Theme.muted
        }
        Flow {
            id: chips
            anchors.top: head.bottom
            anchors.topMargin: 6
            width: parent.width
            spacing: 6
            Repeater {
                model: cr.options
                Rectangle {
                    required property var modelData
                    readonly property bool isChosen: modelData[0] === cr.chosen
                    readonly property bool isInUse: modelData[0] === cr.inUse
                    width: cl.implicitWidth + 20
                    height: 26
                    radius: Theme.radiusControl
                    color: isChosen && cr.chosen !== cr.inUse ? Theme.accentSoft : isChosen && cr.selected ? Theme.raised : "transparent"
                    border.color: isInUse ? Theme.accent : isChosen ? Theme.subtext : Theme.border
                    border.width: Theme.borderWidth
                    Behavior on color { ColorAnimation { duration: Theme.motion } }
                    Label {
                        id: cl
                        anchors.centerIn: parent
                        text: parent.modelData[1]
                        small: true
                        font.features: { "tnum": 1 }
                        color: parent.isChosen ? (cr.chosen !== cr.inUse ? Theme.accent : Theme.text) : Theme.subtext
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            cr.forceActiveFocus();
                            if (parent.isChosen) root.apply(); else cr.picked(parent.modelData[0]);
                        }
                    }
                }
            }
        }
    }
}
