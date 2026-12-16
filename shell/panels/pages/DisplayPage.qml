import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import qs.services
import qs.components

// Display (ADR 0203), plain and calm (ADR 0200). The answer first: which
// screen, how sharp, how fast, how large. Then the screens side by side
// when there is more than one, brightness, night light, and four rows that
// step with Left and Right: resolution, refresh rate, scale, rotation.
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
    readonly property var turns: [[0, "Normal"], [1, "Turned right"], [2, "Upside down"], [3, "Turned left"]]
    readonly property bool changed: cur !== null && mode !== null
        && (mode.width !== cur.width || mode.height !== cur.height
            || Math.abs(mode.refresh - cur.refresh) >= 0.01 || step !== cur.scale || turn !== (cur.transform || 0))

    function scaleText(s) { return String(Math.round(s / 120 * 100) / 100) + "×"; }
    function sizeText(k) { return k.replace("x", " × "); }
    function workspace(m, s) {
        const w = Math.round(m.width * 120 / s), h = Math.round(m.height * 120 / s);
        return root.turn % 2 === 1 ? h + " × " + w : w + " × " + h;
    }
    function turnText(t) { return (root.turns.find(x => x[0] === t) || [0, "Flipped"])[1]; }
    function screenWord(s) { return s.internal ? "Built-in" : s.title; }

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
        else if (scaleRow.activeFocus) h.push(["←→", "Scale"]);
        else if (turnRow.activeFocus) h.push(["←→", "Rotation"]);
        if (root.changed) h.push(["A", "Try it"], ["⌫", "Undo"]);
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
                    text: root.cur ? root.sizeText(root.size || (root.cur.width + "x" + root.cur.height)) : ""
                    font.pixelSize: Math.round(26 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    font.features: { "tnum": 1 }
                    color: root.changed ? Theme.accent : Theme.text
                }
                Label {
                    width: parent.width
                    text: summary.said !== "" ? "✓ " + summary.said
                        : !root.cur ? "" : [root.screenWord(root.cur),
                            root.mode ? Math.round(root.mode.refresh) + " Hz" : "",
                            root.scaleText(root.step),
                            root.turn !== 0 ? root.turnText(root.turn) : ""].filter(s => s !== "").join(" · ")
                    small: true
                    color: summary.said !== "" ? Theme.success : Theme.muted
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
                    Label {
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, parent.width - 10)
                        text: root.screenWord(parent.modelData)
                        small: true
                        color: parent.chosen ? Theme.accent : Theme.subtext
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
            value: Status.nightLight ? "On" : "Off"
            valueColor: Status.nightLight ? Theme.accent : (selected ? Theme.subtext : Theme.muted)
            onActivated: {
                if (root.trying) { root.keep(); return; }
                const on = !Status.nightLight;
                Status.setNightLight(on);
                say(on ? "On" : "Off");
            }
        }

        // The screen's own settings: each steps with Left and Right; a
        // change shows in the accent until it is tried.
        PanelRow {
            id: sizeRow
            Layout.fillWidth: true
            visible: root.cur !== null
            icon: "monitor"
            title: "Resolution"
            detail: root.sizes.indexOf(root.size) === 0 ? "Native" : ""
            value: root.sizeText(root.size)
            valueColor: root.cur && root.size !== root.cur.width + "x" + root.cur.height ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            atStart: root.sizes.indexOf(root.size) <= 0
            atEnd: root.sizes.indexOf(root.size) >= root.sizes.length - 1
            onStepped: by => root.stepSize(by)
            onActivated: root.apply()
        }
        PanelRow {
            id: rateRow
            Layout.fillWidth: true
            visible: root.cur !== null
            icon: "gauge"
            title: "Refresh rate"
            value: root.mode ? Math.round(root.mode.refresh) + " Hz" : ""
            valueColor: root.cur && root.mode && Math.abs(root.mode.refresh - root.cur.refresh) >= 0.01 ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: root.rates.length > 1
            atStart: root.rates.indexOf(root.mode) <= 0
            atEnd: root.rates.indexOf(root.mode) >= root.rates.length - 1
            onStepped: by => root.stepRate(by)
            onActivated: root.apply()
        }
        PanelRow {
            id: scaleRow
            Layout.fillWidth: true
            visible: root.cur !== null
            icon: "scaling"
            title: "Scale"
            detail: root.mode ? root.workspace(root.mode, root.step) + " space" : ""
            value: root.scaleText(root.step)
            valueColor: root.cur && root.step !== root.cur.scale ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            atStart: root.scales.indexOf(root.step) <= 0
            atEnd: root.scales.indexOf(root.step) >= root.scales.length - 1
            onStepped: by => root.stepScale(by)
            onActivated: root.apply()
        }
        PanelRow {
            id: turnRow
            Layout.fillWidth: true
            visible: root.cur !== null
            icon: "rotate"
            title: "Rotation"
            value: root.turnText(root.turn)
            valueColor: root.cur && root.turn !== (root.cur.transform || 0) ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            onStepped: by => root.stepTurn(by)
            onActivated: root.apply()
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
}
