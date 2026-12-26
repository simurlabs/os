import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.services
import qs.components
import "../../services/Display.js" as Display
import "../../services/ScreenLight.js" as ScreenLight

// Display (ADR 0254, after 0203, 0214): the screens as they are laid out
// are the panel's picture. Every screen is drawn to its true proportion,
// with the desktop's own wallpaper (or the theme's face) and its number,
// name and size; the main screen wears "Main", a screen showing a copy of
// another and a screen that is off sit in a tray under the drawing. Drag
// a screen, or Shift with an arrow key, and it snaps edge to edge beside
// another, gliding to its place on the render thread.
// Under the drawing: brightness and night light, then the chosen screen's
// own settings: on or off (never the last one), main screen, a copy of
// another, text size, rotation and variable refresh where the screen
// takes it. Each screen runs at its own (native) resolution and the
// fastest rate it offers there (`simurvan monitors apply`, ADR 0275); the
// line under its name says both, and nothing here changes them. Changes
// on every screen gather into one layout, tried together for 15 seconds (`simurvan monitors try
// --layout`, ADR 0189): Enter keeps it, Esc puts it back, and it goes back
// by itself otherwise.
// ADR 0287: only what a person needs. From the bar there is no title
// and no line of numbers: the screens (when there are two or more),
// brightness, night light, then the chosen screen's own choices; the
// numbers behind them stay for a screen reader. Choices are the panels'
// pills (ADR 0286).
FocusScope {
    id: root
    // ADR 0301: the sections are the column inside the scroll.
    readonly property Item arrivalSections: col
    property Item first: root.many ? map : (bright.visible ? bright : nightRow)
    // Review of #341: the chosen screen's name and numbers, always there
    // for a screen reader on the page itself, whether or not a line shows.
    Accessible.role: Accessible.Pane
    Accessible.name: "Display"
    Accessible.description: root.cur ? Display.screenTitle(root.cur) + ". " + Display.summary(root.cur.width, root.cur.height, root.cur.refresh, root.cur.scale, root.cur.transform || 0) : ""
    // Review of #341: the screens arrive after the panel first places the
    // keyboard. With two or more, the map is the first stop: take it there
    // once, unless the person has already moved on from where it landed.
    property bool placedOnMap: false
    function placeOnMap() {
        // Only for the first list: a screen plugged in later never takes
        // the keyboard from where the person is.
        if (root.placedOnMap)
            return;
        root.placedOnMap = true;
        if (!root.many)
            return;
        const f = root.Window.activeFocusItem;
        if (f === null || f === root || f === bright || f === nightRow || Display.isInside(f, bright) || Display.isInside(f, nightRow))
            map.forceActiveFocus();
    }
    // As tall as its rows, up to the room the screen leaves above or under
    // the bar; past that the rows scroll, and the chosen one is kept in
    // view.
    readonly property real room: root.Window.window ? root.Window.window.height - (Layers.bar.height || 34) - 48 - 36 : col.implicitHeight
    implicitHeight: Math.min(col.implicitHeight, root.room)

    // The screens, as `simurvan monitors list` gives them, and the panel's
    // drafts of them (Display.draftOf), in the same order.
    property var screens: []
    property var drafts: []
    property string main: ""
    property bool loading: true
    property string error: ""
    property string chosenScreen: ""
    readonly property int at: {
        const i = screens.findIndex(s => s.name === chosenScreen);
        return i >= 0 ? i : (screens.length > 0 ? 0 : -1);
    }
    readonly property var cur: at >= 0 ? screens[at] : null
    readonly property var d: at >= 0 && at < drafts.length ? drafts[at] : null
    readonly property string nowMain: (screens.find(s => s.main) || {}).name || ""
    readonly property var numbers: Display.numbers(drafts)
    readonly property int shownCount: drafts.filter(x => Display.shows(x)).length
    readonly property bool many: screens.length > 1

    // ADR 0337: the chosen screen's card, opened from its own tile (a
    // right click, a second click, or Menu / Shift+F10 on the map) or from
    // a right click on its empty desktop. Every per-screen setting lives in
    // it, so the panel itself is the screens and the light.
    property bool cardOpen: false

    property bool trying: false
    property int secondsLeft: 0
    property bool applying: false
    property bool identifying: false

    // The chosen screen's choices.
    readonly property string size: d ? d.w + "x" + d.h : ""
    readonly property var rates: cur ? cur.modes.filter(m => m.width + "x" + m.height === size) : []
    readonly property var mode: d ? (rates.find(m => Math.abs(m.refresh - d.refresh) < 0.01) || rates[0] || null) : null
    readonly property var scales: mode ? mode.scales : []
    readonly property bool changed: drafts.length === screens.length && screens.length > 0 && (screens.some((s, i) => Display.differs(s, drafts[i])) || (main !== "" && main !== nowMain))
    readonly property string pending: changed ? Display.pendingLine(screens, drafts, main, at) : ""

    // The sizes the chosen screen offers, largest first, native marked.
    readonly property var sizes: cur ? Display.sizesOf(cur.modes, cur.native) : []

    function scaleText(s) {
        return Display.scaleText(s);
    }
    function sizeText(k) {
        return k.replace("x", " × ");
    }
    function workspace(m, s) {
        return Display.space(m.width, m.height, s, root.d ? root.d.turn : 0);
    }
    function wordOf(i) {
        return i >= 0 && i < screens.length ? Display.screenWord(screens[i]) : "";
    }
    // A built-in screen off by the closed lid (ADR 0160): the lid owns it.
    function lidOff(i) {
        const s = screens[i];
        return !!s && s.internal && s.disabled && !s.turned_off && shownCount > 0 && drafts[i] && !drafts[i].enabled;
    }

    // A right click on a screen's empty desktop (ADR 0337) asks for that
    // screen's card: opened once the screens are read.
    function answerAsk() {
        if (Ui.askScreen === "" || root.loading)
            return;
        const i = root.screens.findIndex(x => x.name === Ui.askScreen);
        Ui.askScreen = "";
        if (i >= 0)
            openCard(i);
    }
    Connections {
        target: Ui
        function onAskScreenChanged() {
            root.answerAsk();
        }
    }

    function openCard(i) {
        if (i < 0 || i >= screens.length)
            return;
        pick(i);
        root.cardOpen = true;
        Qt.callLater(() => card.forceActiveFocus());
    }
    function closeCard() {
        if (!root.cardOpen)
            return;
        root.cardOpen = false;
        map.forceActiveFocus();
    }
    // A size: at its fastest rate, the text size kept when that size can
    // show it sharp, else the nearest one it can (Display.modeFor).
    function setSize(k) {
        const m = Display.modeFor(root.cur ? root.cur.modes : [], k, 0, root.d ? root.d.step : 120);
        if (m)
            edit(x => {
                x.w = m.width;
                x.h = m.height;
                x.refresh = m.refresh;
                x.step = m.step;
            }, root.at);
    }
    function setRate(hz) {
        const m = Display.modeFor(root.cur ? root.cur.modes : [], root.size, hz, root.d ? root.d.step : 120);
        if (m)
            edit(x => {
                x.refresh = m.refresh;
                x.step = m.step;
            }, root.at);
    }

    function pick(i) {
        if (i >= 0 && i < screens.length)
            root.chosenScreen = screens[i].name;
    }
    function reload() {
        root.loading = true;
        lister.running = true;
    }
    // Every change goes through here: the drafts copied, changed, and made
    // whole again (Display.settle), so the drawing is always a layout that
    // can be tried. `keep` names the screen that keeps its place.
    function edit(fn, keep) {
        if (root.trying || root.at < 0)
            return;
        const copy = root.drafts.map(x => Object.assign({}, x));
        fn(copy[root.at], copy);
        root.drafts = Display.settle(copy, keep, root.drafts);
        if (root.main !== "" && !Display.shows(root.drafts.find(x => x.name === root.main))) {
            const n = root.drafts.find(x => Display.shows(x));
            root.main = n ? n.name : "";
        }
    }
    function undo() {
        root.drafts = root.screens.map(s => Display.draftOf(s));
        root.main = root.nowMain;
    }

    function stepScale(by) {
        const i = root.scales.indexOf(root.d.step) + by;
        if (i >= 0 && i < root.scales.length)
            setScale(root.scales[i]);
    }
    function setScale(v) {
        edit(x => x.step = v, root.at);
    }
    function setTurn(v) {
        edit(x => x.turn = ((v % 4) + 4) % 4, root.at);
    }

    // On and off: never the last screen with a picture of its own, and
    // never a built-in screen under a closed lid.
    function setOn(on) {
        if (!root.d || root.lidOff(root.at))
            return;
        if (!on && Display.shows(root.d) && root.shownCount <= 1) {
            summary.say("One screen always stays on");
            return;
        }
        const name = root.d.name;
        edit((x, all) => {
            x.enabled = on;
            if (on) {
                // In at the end of the row: settle finds it a place.
                const b = Display.box(all);
                x.mirror = "";
                x.x = b.x + b.w;
                x.y = b.y;
            } else {
                for (const o of all)
                    if (o.mirror === name)
                        o.mirror = "";
            }
        }, on ? undefined : undefined);
    }
    function setMirror(name) {
        if (!root.d)
            return;
        const me = root.d.name;
        if (name !== "" && root.shownCount <= 1 && Display.shows(root.d)) {
            summary.say("One screen always shows its own picture");
            return;
        }
        edit((x, all) => {
            x.mirror = name;
            if (name === "")
                return;
            for (const o of all)
                if (o.mirror === me)
                    o.mirror = "";
        });
    }
    // ADR 0337: the main screen is chosen on the map, by the mark at each
    // screen's top right corner (or M on the map), and tried at once.
    function makeMain(i) {
        const j = i === undefined ? root.at : i;
        const x = j >= 0 && j < root.drafts.length ? root.drafts[j] : null;
        if (root.trying || root.applying || !x || !Display.shows(x) || root.main === x.name)
            return;
        pick(j);
        root.main = x.name;
        apply();
    }
    function move(dir) {
        if (root.trying || !root.d || !Display.shows(root.d))
            return;
        const p = Display.nudge(root.drafts, root.at, dir);
        if (p)
            edit(x => {
                x.x = p.x;
                x.y = p.y;
            }, root.at);
    }
    function drop(i, lx, ly) {
        root.pick(i);
        const p = Display.snap(root.drafts, i, lx, ly);
        edit(x => {
            x.x = p.x;
            x.y = p.y;
        }, i);
    }

    function apply() {
        // While a change is tried, Enter keeps it.
        if (root.trying) {
            keep();
            return;
        }
        if (!root.changed || root.applying)
            return;
        root.applying = true;
        tryer.command = ["simurvan", "monitors", "try", "--layout", Display.layoutJson(root.screens, root.drafts, root.main)];
        tryer.running = true;
    }
    function keep() {
        if (!root.trying)
            return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "keep"]);
        summary.say("Kept");
        Qt.callLater(reload);
    }
    function revert() {
        if (!root.trying)
            return;
        countdown.stop();
        root.trying = false;
        Quickshell.execDetached(["simurvan", "monitors", "revert"]);
        summary.say("Put back");
        revertDone.restart();
    }
    function identify() {
        root.identifying = true;
        identifyEnd.restart();
    }

    Component.onCompleted: reload()

    // ADR 0317: an external screen's own brightness, over its cable (ADR
    // 0314). Read once per screen while the panel is open, after it is
    // drawn and never in its way (ADR 0313); its row shows only once the
    // screen said its level. Writes go to ScreenLights, which outlives the
    // page: one at a time, at most one per 200 ms, each screen's last
    // value always written.
    property var lights: ({}) // name → percent; -1: cannot be set this way
    property var lightAsked: ({}) // names asked while the panel is open: each once
    readonly property int light: cur && ScreenLight.asks(cur) && lights[cur.name] !== undefined ? lights[cur.name] : -1
    onCurChanged: Qt.callLater(root.readLight)
    onLoadingChanged: if (!loading)
        Qt.callLater(root.readLight)
    function setLight(name, p) {
        const m = Object.assign({}, root.lights);
        if (p === null)
            delete m[name];
        else
            m[name] = p;
        root.lights = m;
    }
    function forget(name) {
        const m = Object.assign({}, root.lightAsked);
        delete m[name];
        root.lightAsked = m;
    }
    function readLight() {
        if (root.loading || lightReader.running || !ScreenLight.asks(root.cur) || root.lightAsked[root.cur.name])
            return;
        // A write for it waits or runs: read once it has settled.
        if (!ScreenLights.takesRead(root.cur.name))
            return;
        root.lightAsked = Object.assign({}, root.lightAsked, {
            [root.cur.name]: true
        });
        lightReader.asked = root.cur.name;
        lightReader.code = -1;
        lightReader.text = null;
        lightReader.command = ["simurvan", "monitors", "brightness", root.cur.name];
        lightReader.running = true;
    }
    function moveLight(v) {
        if (!root.cur)
            return;
        const name = root.cur.name;
        root.setLight(name, Math.max(0, Math.min(100, Math.round(v))));
        ScreenLights.move(name, v);
    }
    Connections {
        target: ScreenLights
        // A write the screen refused: what it says is read again, once
        // nothing more for it waits (Greptile on #374).
        function onRefused(name) {
            root.setLight(name, null);
            root.forget(name);
        }
        function onSettled(name) {
            if (root.lights[name] === undefined) {
                root.forget(name);
                Qt.callLater(root.readLight);
            }
        }
    }
    Process {
        id: lightReader
        property string asked: ""
        property int code: -1
        property var text: null
        // The reply is read once both the exit and the whole output are in.
        function settle() {
            if (code < 0 || text === null)
                return;
            const r = ScreenLight.readResult(code, text, asked);
            if (r.kind === "unsupported")
                root.setLight(asked, -1);
            else if (r.kind === "level" && ScreenLights.takesRead(asked))
                root.setLight(asked, r.percent);
            else if (r.kind === "level")
                // A write began meanwhile: its settling reads again.
                root.forget(asked);
            Qt.callLater(root.readLight);
        }
        stdout: StdioCollector {
            onStreamFinished: {
                lightReader.text = text;
                lightReader.settle();
            }
        }
        onExited: c => {
            lightReader.code = c;
            lightReader.settle();
        }
    }

    Process {
        id: lister
        command: ["simurvan", "monitors", "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                let got = [];
                try {
                    got = JSON.parse(text);
                    root.error = "";
                } catch (e) {
                    root.error = "The screens could not be read.";
                }
                root.loading = false;
                root.screens = got;
                root.drafts = got.map(s => Display.draftOf(s));
                Qt.callLater(root.placeOnMap);
                root.main = root.nowMain;
                if (!got.find(x => x.name === root.chosenScreen)) {
                    const f = got.find(x => x.focused && !x.disabled) || got.find(x => !x.disabled) || got[0];
                    root.chosenScreen = f ? f.name : "";
                }
                root.answerAsk();
            }
        }
        onExited: code => {
            if (code !== 0) {
                root.loading = false;
                root.error = "The screens could not be read.";
            }
        }
    }
    Process {
        id: tryer
        stderr: StdioCollector {
            id: tryErr
        }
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
    Timer {
        id: revertDone
        interval: 800
        onTriggered: root.reload()
    }
    Timer {
        id: identifyEnd
        interval: 2600
        onTriggered: root.identifying = false
    }
    // A screen plugged in or out while the panel is open: read again
    // (not while a change is being tried: the revert owns the screens).
    Timer {
        id: relist
        interval: 400
        onTriggered: if (!root.trying && !root.applying)
            root.reload()
    }
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            const n = event.name;
            if (n === "monitoradded" || n === "monitorremoved" || n === "monitoraddedv2" || n === "monitorremovedv2" || n === "configreloaded")
                relist.restart();
        }
    }

    Keys.onPressed: event => {
        const k = event.key;
        if (root.trying && (k === Qt.Key_Return || k === Qt.Key_Enter)) {
            keep();
            event.accepted = true;
        } else if (root.trying && k === Qt.Key_Escape) {
            revert();
            event.accepted = true;
        } else if (k === Qt.Key_Escape && root.cardOpen) {
            closeCard();
            event.accepted = true;
        } else if (!root.trying && k === Qt.Key_A && root.changed) {
            apply();
            event.accepted = true;
        } else if (!root.trying && k === Qt.Key_Backspace && root.changed) {
            undo();
            event.accepted = true;
        } else if (k === Qt.Key_I && root.many) {
            identify();
            event.accepted = true;
        }
    }

    // ADR 0200: the keyboard never falls off the panel.
    property Item last: null
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                Qt.callLater(() => {
                    const t = root.last && root.last.visible ? root.last : root.first;
                    if (t && (root.Window.activeFocusItem === null || root.Window.activeFocusItem === root))
                        t.forceActiveFocus();
                });
            else if (f !== null && root.isMine(f)) {
                root.last = f;
                root.reveal(f);
            }
        }
    }
    function reveal(item) {
        const p = item.mapToItem(col, 0, 0);
        if (p.y < flick.contentY)
            flick.contentY = Math.max(0, p.y - 8);
        else if (p.y + item.height > flick.contentY + flick.height)
            flick.contentY = Math.min(col.implicitHeight - flick.height, p.y + item.height - flick.height + 8);
    }
    function isMine(item) {
        for (let p = item; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight
        interactive: contentHeight > height + 1
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick

        ColumnLayout {
            id: col
            width: flick.width
            spacing: 4

            // The title only when there is a way back (ADR 0286).
            PageHeader {
                Layout.fillWidth: true
                Layout.bottomMargin: 2
                visible: showBack
                title: "Display"
                onBack: Ui.back()
            }

            // The answer first: this screen, as it is now, or what a change
            // waiting will do.
            Item {
                id: summary
                Layout.fillWidth: true
                Layout.bottomMargin: 4
                implicitHeight: sumCol.implicitHeight
                visible: root.cur !== null && (summary.said !== "" || root.changed || (root.d !== null && !Display.shows(root.d)))
                Accessible.role: Accessible.StaticText
                // What the line says; the screen's numbers are on the page.
                Accessible.name: sumText.text
                property string said: ""
                function say(t) {
                    said = t;
                    sayTimer.restart();
                }
                Timer {
                    id: sayTimer
                    interval: 1800
                    onTriggered: summary.said = ""
                }
                Column {
                    id: sumCol
                    width: parent.width
                    spacing: 2
                    Label {
                        id: sumText
                        width: parent.width
                        text: summary.said !== "" ? "✓ " + summary.said : !root.cur ? "" : root.pending !== "" ? root.pending + (root.trying ? ". Enter keeps it, Esc puts it back." : ". Enter tries it.") : root.d && !Display.shows(root.d) ? Display.stateLine(root.cur, root.d, root.screens, root.drafts) : Display.summary(root.cur.width, root.cur.height, root.cur.refresh, root.cur.scale, root.cur.transform || 0)
                        small: true
                        wrapMode: Text.WordWrap
                        elide: Text.ElideNone
                        maximumLineCount: 2
                        font.features: {
                            "tnum": 1
                        }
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

            // ADR 0295: the panel opens on its own icon, large, as every
            // panel does: the bar's screen, and beside it the brightness in
            // large type (or, where the computer cannot set it, the screen's
            // name).
            Item {
                id: hero
                Layout.fillWidth: true
                Layout.bottomMargin: 6
                implicitHeight: glyph.height
                Accessible.role: Accessible.StaticText
                Accessible.name: Status.brightness !== null ? "Brightness " + Math.round(Status.brightness || 0) + " percent" : (root.cur ? Display.screenTitle(root.cur) : "Display")
                Icon {
                    id: glyph
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    name: "monitor"
                    size: 44
                    color: Theme.text
                }
                Row {
                    id: heroRow
                    anchors.left: glyph.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 3
                    Label {
                        id: heroBig
                        // #349 review: a long screen name is shortened in
                        // the room after the icon, never cut at the edge.
                        width: Math.min(implicitWidth, heroRow.width - (heroUnit.visible ? heroUnit.width + heroRow.spacing : 0))
                        elide: Text.ElideRight
                        text: Status.brightness !== null ? Math.round(Status.brightness || 0) : (root.cur ? Display.screenTitle(root.cur) : "Display")
                        font.pixelSize: Math.round((Status.brightness !== null ? 40 : 26) * Appearance.textScale)
                        font.weight: Font.DemiBold
                        font.features: {
                            "tnum": 1
                        }
                        color: Theme.text
                    }
                    Label {
                        id: heroUnit
                        anchors.baseline: heroBig.baseline
                        visible: Status.brightness !== null
                        text: "%"
                        font.pixelSize: Math.round(18 * Appearance.textScale)
                        font.weight: Font.DemiBold
                        color: Theme.accent
                    }
                }
            }

            // The drawing: the layout to scale, the panel's picture.
            Item {
                id: map
                Layout.fillWidth: true
                Layout.topMargin: 4
                // Every screen, even one: its tile is where its card opens
                // (ADR 0337). Arranging needs two.
                visible: root.screens.length > 0
                implicitHeight: visible ? stage.height + (tray.visible ? tray.implicitHeight + 10 : 0) : 0
                activeFocusOnTab: true
                // Left is left on every desk: the drawing is never mirrored.
                LayoutMirroring.enabled: false
                LayoutMirroring.childrenInherit: true
                Accessible.role: Accessible.List
                Accessible.name: "Screens"
                Accessible.description: root.cur ? Display.screenTitle(root.cur) + ", " + Display.stateLine(root.cur, root.d, root.screens, root.drafts) : ""

                // Screens left to right, as numbered.
                readonly property var order: root.drafts.map((x, i) => i).sort((a, b) => (root.numbers[root.drafts[a].name] || 0) - (root.numbers[root.drafts[b].name] || 0))
                Keys.onPressed: event => {
                    const k = event.key, shift = event.modifiers & Qt.ShiftModifier;
                    const dir = (k === Qt.Key_Left || k === Qt.Key_H) ? "left" : (k === Qt.Key_Right || k === Qt.Key_L) ? "right" : (k === Qt.Key_Up || k === Qt.Key_K) ? "up" : (k === Qt.Key_Down || k === Qt.Key_J) ? "down" : "";
                    if (shift && dir !== "") {
                        root.move(dir);
                    } else if (dir === "left" || dir === "right") {
                        const o = map.order, p = o.indexOf(root.at) + (dir === "left" ? -1 : 1);
                        if (p >= 0 && p < o.length)
                            root.pick(o[p]);
                    } else if (k === Qt.Key_Menu || (k === Qt.Key_F10 && shift)) {
                        root.openCard(root.at);
                    } else if (k === Qt.Key_M) {
                        root.makeMain();
                    } else if ((k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) && !root.trying) {
                        // A change waiting is tried; else the screen opens.
                        if (root.changed)
                            root.apply();
                        else
                            root.openCard(root.at);
                    } else {
                        return;
                    }
                    event.accepted = true;
                }

                // The box the drawing is scaled to; held still while a screen
                // is dragged, so the others stay put under the pointer.
                readonly property var live: Display.box(root.drafts)
                property var held: null
                readonly property var b: held || live
                // The tiles' room: the card above its facts row (ADR 0322).
                readonly property real desk: stage.height - (factsRow.visible ? factsRow.height : 0)
                readonly property real k: Math.min((stage.width - 56) / b.w, (map.desk - 64) / b.h)
                readonly property real ox: (stage.width - b.w * k) / 2 - b.x * k
                readonly property real oy: (map.desk - b.h * k) / 2 - b.y * k
                // Where a dragged screen will land, drawn as an outline.
                property var ghost: null
                property int ghostOf: -1

                // The desk the screens stand on: a quiet field, softly
                // rounded inside the square card.
                Rectangle {
                    id: stage
                    width: parent.width
                    height: 196 + (factsRow.visible ? factsRow.height : 0)
                    radius: Theme.radiusInner
                    color: Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.045 : 0.04)
                    border.width: map.activeFocus ? Theme.borderWidth : 0
                    border.color: Theme.border
                    clip: true

                    // The landing place while dragging.
                    Rectangle {
                        visible: map.ghost !== null && map.ghostOf >= 0
                        readonly property var sz: map.ghostOf >= 0 && root.drafts[map.ghostOf] ? Display.logical(root.drafts[map.ghostOf]) : ({
                                w: 0,
                                h: 0
                            })
                        x: map.ghost ? map.ox + map.ghost.x * map.k : 0
                        y: map.ghost ? map.oy + map.ghost.y * map.k : 0
                        width: sz.w * map.k
                        height: sz.h * map.k
                        radius: Theme.radiusSmall
                        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.10)
                        border.color: Theme.accent
                        border.width: 1
                    }

                    Repeater {
                        // By count, so each screen keeps its tile (and its
                        // motion) while the drafts change under it.
                        model: root.screens.length
                        ScreenTile {}
                    }

                    // The chosen screen's facts (ADR 0322): its resolution
                    // at the left; its size, pixel density and refresh at
                    // the right, all in one colour, tabular digits.
                    // Read, never pointed at: no hover, no tip, no pointer
                    // of its own (Saman, 2026-12-25). It changes with the
                    // chosen screen and never repeats its name.
                    Item {
                        id: factsRow
                        readonly property var facts: Display.facts(root.cur)
                        visible: facts !== null
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.leftMargin: 16
                        anchors.rightMargin: 16
                        height: Math.round(36 * Appearance.textScale)
                        Accessible.role: Accessible.StaticText
                        Accessible.name: facts ? [facts.res, facts.inches !== "" ? facts.inches + " inches, " + facts.ppi + " pixels per inch" : "", facts.hz !== "" ? facts.hz + " hertz" : ""].filter(x => x !== "").join(", ") : ""

                        Label {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: factsRow.facts ? factsRow.facts.res : ""
                            strong: true
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.text
                        }
                        Row {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 14
                            Repeater {
                                // Each fact: its figure, then its unit, small
                                // and quiet.
                                model: factsRow.facts ? [[factsRow.facts.inches, "in"], [factsRow.facts.ppi, "ppi"], [factsRow.facts.hz, "Hz"]].filter(x => x[0] !== "") : []
                                Row {
                                    required property var modelData
                                    spacing: 3
                                    Label {
                                        id: fig
                                        text: parent.modelData[0]
                                        strong: true
                                        font.features: {
                                            "tnum": 1
                                        }
                                        color: Theme.text
                                    }
                                    Label {
                                        anchors.baseline: fig.baseline
                                        text: parent.modelData[1]
                                        small: true
                                        color: Theme.subtext
                                    }
                                }
                            }
                        }
                    } // end of factsRow

                    // Each screen shows its number for a moment (I).
                    IconButton {
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 6
                        name: "eye"
                        label: "Show each screen's number on it"
                        onClicked: root.identify()
                    }
                }

                // Screens with no place of their own: off, or showing a copy.
                Flow {
                    id: tray
                    anchors.top: stage.bottom
                    anchors.topMargin: 10
                    width: parent.width
                    spacing: 8
                    visible: root.drafts.some(x => !Display.shows(x))
                    Repeater {
                        model: root.screens.length
                        Rectangle {
                            id: chip
                            required property int index
                            readonly property var dd: root.drafts[index] || null
                            readonly property bool chosen: root.at === index
                            visible: dd !== null && !Display.shows(dd)
                            width: chipRow.implicitWidth + 20
                            height: 30
                            radius: Theme.radiusSmall
                            color: chosen ? Theme.accentSoft : chipMouse.containsMouse ? Theme.glassHover : "transparent"
                            border.width: Theme.borderWidth
                            border.color: chosen ? Theme.accent : Theme.border
                            Row {
                                id: chipRow
                                anchors.centerIn: parent
                                spacing: 8
                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: String(root.numbers[chip.dd ? chip.dd.name : ""] || "")
                                    small: true
                                    strong: true
                                    font.features: {
                                        "tnum": 1
                                    }
                                    color: chip.chosen ? Theme.accent : Theme.subtext
                                }
                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: chip.dd ? root.wordOf(chip.index) + " · " + Display.stateLine(root.screens[chip.index], chip.dd, root.screens, root.drafts) : ""
                                    small: true
                                    color: chip.chosen ? Theme.text : Theme.subtext
                                }
                            }
                            MouseArea {
                                id: chipMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.pick(chip.index);
                                    map.forceActiveFocus();
                                }
                            }
                        }
                    }
                }
            }

            // The chosen screen's card (ADR 0337), under the map with its
            // notch on that screen's tile: who it is, then every setting it
            // has. Closed, the panel is the screens and the light.
            FocusScope {
                id: card
                Layout.fillWidth: true
                Layout.topMargin: 4
                visible: root.cardOpen && root.cur !== null
                implicitHeight: visible ? cardBody.implicitHeight + 10 : 0
                activeFocusOnTab: false
                Accessible.role: Accessible.Pane
                Accessible.name: root.cur ? Display.screenTitle(root.cur) + " settings" : ""
                onActiveFocusChanged: if (activeFocus && first.visible)
                    first.forceActiveFocus()
                readonly property Item first: resRow.visible ? resRow : scaleRow
                // Where the chosen tile's middle is, across the card.
                readonly property real aim: {
                    if (!root.d || !Display.shows(root.d))
                        return width / 2;
                    const z = Display.logical(root.d);
                    return Math.max(18, Math.min(width - 18, map.ox + (root.d.x + z.w / 2) * map.k));
                }
                // The notch, pointing up at the tile.
                Rectangle {
                    x: card.aim - width / 2
                    y: 4
                    width: 14
                    height: 14
                    rotation: 45
                    color: Theme.raised
                    border.width: Theme.borderWidth
                    border.color: Theme.border
                }
                Rectangle {
                    id: cardFace
                    anchors.fill: parent
                    anchors.topMargin: 10
                    radius: Theme.radiusInner
                    color: Theme.raised
                    border.width: Theme.borderWidth
                    border.color: Theme.border
                    // The notch's seam, covered.
                    Rectangle {
                        x: card.aim - 8
                        y: 0
                        width: 16
                        height: Theme.borderWidth + 1
                        color: Theme.raised
                    }
                }
                ColumnLayout {
                    id: cardBody
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.topMargin: 16
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 0
                    // Who it is: its number, its name, its size; a way out.
                    Item {
                        Layout.fillWidth: true
                        implicitHeight: 40
                        Label {
                            id: cardNum
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            visible: root.many
                            text: root.cur ? String(root.numbers[root.cur.name] || "") : ""
                            strong: true
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.accent
                        }
                        Column {
                            anchors.left: cardNum.visible ? cardNum.right : parent.left
                            anchors.leftMargin: cardNum.visible ? 10 : 0
                            anchors.right: cardClose.left
                            anchors.verticalCenter: parent.verticalCenter
                            Label {
                                width: parent.width
                                text: root.cur ? Display.screenTitle(root.cur) : ""
                                strong: true
                                color: Theme.text
                            }
                            Label {
                                width: parent.width
                                text: root.cur && root.d ? Display.cardLine(root.cur, root.d) : ""
                                small: true
                                font.features: {
                                    "tnum": 1
                                }
                                color: Theme.subtext
                            }
                        }
                        IconButton {
                            id: cardClose
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            name: "x"
                            label: "Close this screen's settings"
                            onClicked: root.closeCard()
                        }
                    }
                    ChoiceRow {
                        id: resRow
                        Layout.fillWidth: true
                        visible: root.d !== null && Display.shows(root.d) && root.sizes.length > 1
                        title: "Resolution"
                        options: root.sizes.map(z => [z.key, z.label])
                        chosen: root.size
                        inUse: root.cur ? root.cur.width + "x" + root.cur.height : ""
                        onPicked: v => root.setSize(v)
                    }
                    ChoiceRow {
                        id: hzRow
                        Layout.fillWidth: true
                        visible: root.d !== null && Display.shows(root.d) && root.rates.length > 1
                        title: "Refresh rate"
                        options: Display.ratesOf(root.cur ? root.cur.modes : [], root.size).map(hz => [String(hz), Display.rateLabel(hz)])
                        chosen: root.d ? String(Display.rateKey(root.d.refresh)) : ""
                        inUse: root.cur ? String(Display.rateKey(root.cur.refresh)) : ""
                        onPicked: v => root.setRate(Number(v))
                    }
                    ChoiceRow {
                        id: scaleRow
                        Layout.fillWidth: true
                        visible: root.d !== null && Display.shows(root.d)
                        title: "Text size"
                        options: Display.niceScales(root.scales, [root.cur ? root.cur.scale : 0, root.d ? root.d.step : 0]).map(x => [String(x), root.scaleText(x)])
                        chosen: root.d ? String(root.d.step) : ""
                        inUse: root.cur ? String(root.cur.scale) : ""
                        onPicked: v => root.setScale(Number(v))
                    }
                    ChoiceRow {
                        id: turnRow
                        Layout.fillWidth: true
                        visible: root.d !== null && Display.shows(root.d)
                        title: "Rotation"
                        options: [0, 1, 2, 3].map(t => [String(t), Display.turnShort(t)])
                        chosen: root.d ? String(root.d.turn) : ""
                        inUse: root.cur ? String(root.cur.transform || 0) : ""
                        onPicked: v => root.setTurn(Number(v))
                    }
                    PanelRow {
                        id: onRow
                        Layout.fillWidth: true
                        visible: root.many && root.d !== null
                        icon: "monitor"
                        title: "Use this screen"
                        detail: root.lidOff(root.at) ? "Off while the lid is closed" : root.d && Display.shows(root.d) && root.shownCount <= 1 ? "The only screen on" : ""
                        Toggle {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            label: "Use this screen"
                            activeFocusOnTab: false
                            opacity: root.lidOff(root.at) ? 0.4 : 1
                            on: root.d ? root.d.enabled : false
                            onToggled: onRow.activated()
                        }
                        onActivated: root.setOn(!(root.d && root.d.enabled))
                    }
                    // ADR 0317: this screen's own brightness, once it said it.
                    VolumeRow {
                        id: lightRow
                        Layout.fillWidth: true
                        visible: root.light >= 0
                        icon: "sun"
                        title: "Brightness"
                        value: Math.max(0, root.light)
                        onMoved: v => root.moveLight(v)
                    }
                    ChoiceRow {
                        id: mirrorRow
                        Layout.fillWidth: true
                        visible: root.many && root.d !== null && root.d.enabled
                        title: "Shows"
                        options: [["", "Its own picture"]].concat(root.drafts.map((x, i) => [x, i]).filter(p => p[1] !== root.at && Display.shows(p[0])).map(p => [p[0].name, "Copy of " + root.wordOf(p[1])]))
                        chosen: root.d ? root.d.mirror : ""
                        inUse: root.cur ? (root.cur.mirror || "") : ""
                        onPicked: v => root.setMirror(v)
                    }

                }
            }

            // Try, keep, put back: only while a change waits or is tried.
            Item {
                id: strip
                Layout.fillWidth: true
                Layout.topMargin: 8
                implicitHeight: 40
                visible: root.screens.length > 0 && (root.trying || root.applying || root.changed)
                // The time left, as a line that empties on the render thread.
                Item {
                    id: track
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 3
                    visible: root.trying
                    clip: true
                    Rectangle {
                        anchors.fill: parent
                        color: Theme.border
                    }
                    Rectangle {
                        id: fill
                        width: track.width
                        height: parent.height
                        color: Theme.accent
                    }
                    XAnimator {
                        id: drain
                        target: fill
                        from: 0
                        to: (track.LayoutMirroring.enabled ? 1 : -1) * track.width
                        duration: 15000
                    }
                    Connections {
                        target: root
                        function onTryingChanged() {
                            if (root.trying)
                                drain.restart();
                            else {
                                drain.stop();
                                fill.x = 0;
                            }
                        }
                    }
                }
                Label {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: -2
                    width: parent.width - buttons.width - 12
                    text: root.trying ? "Keep this? It goes back in " + root.secondsLeft + " s" : root.applying ? "Trying…" : "Nothing changes until you try it"
                    font.features: {
                        "tnum": 1
                    }
                    color: root.trying ? Theme.text : Theme.muted
                    small: !root.trying
                }
                Row {
                    id: buttons
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.verticalCenterOffset: -2
                    spacing: 8
                    Button {
                        visible: root.trying || root.changed
                        text: root.trying ? "Put back" : "Undo"
                        implicitHeight: 30
                        activeFocusOnTab: false
                        onClicked: root.trying ? root.revert() : root.undo()
                    }
                    Button {
                        visible: root.trying || root.changed
                        primary: true
                        text: root.trying ? "Keep" : "Try"
                        implicitHeight: 30
                        activeFocusOnTab: false
                        onClicked: root.apply()
                    }
                }
            }

            Item {
                Layout.fillWidth: true
                implicitHeight: 6
            }

            // ADR 0290: a hairline between the panel's parts.
            Hairline {
                Layout.topMargin: 2
                Layout.bottomMargin: 6
                visible: root.many
            }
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
                    if (root.trying) {
                        root.keep();
                        return;
                    }
                    const on = !Status.nightLight;
                    Status.setNightLight(on);
                    say(on ? "On" : "Off");
                }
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
        }
    }

    // Each screen's number, large, on the screen itself for a moment.
    // Made only while identifying.
    Variants {
        model: root.identifying ? Quickshell.screens : []
        PanelWindow {
            id: badge
            required property var modelData
            screen: modelData
            readonly property int i: root.screens.findIndex(s => s.name === modelData.name)
            anchors {
                top: true
                left: true
            }
            margins {
                top: 24
                left: 24
            }
            implicitWidth: 360
            implicitHeight: 250
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            mask: Region {}
            WlrLayershell.namespace: "simurvan-identify"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            Surface {
                id: badgeCard
                x: 48
                y: 40
                width: 264
                height: 152
                opacity: 0
                Column {
                    anchors.left: parent.left
                    anchors.leftMargin: 22
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    Label {
                        text: String(root.numbers[badge.modelData.name] || "")
                        font.pixelSize: 64
                        font.weight: Font.DemiBold
                        font.features: {
                            "tnum": 1
                        }
                        color: Theme.accent
                    }
                    Label {
                        text: badge.i >= 0 ? Display.screenTitle(root.screens[badge.i]) : badge.modelData.name
                        strong: true
                    }
                    Label {
                        visible: badge.i >= 0
                        text: badge.modelData.name
                        small: true
                        color: Theme.muted
                    }
                }
                OpacityAnimator on opacity {
                    from: 0
                    to: 1
                    duration: Theme.motionSlow
                    easing.type: Theme.curve
                }
            }
        }
    }

    // One screen on the drawing: its wallpaper (or the theme's face) to
    // its true proportion, its number, name and size, Main on the main
    // screen. A click chooses it; a drag moves it and it snaps into place.
    component ScreenTile: Item {
        id: tile
        required property int index
        readonly property var dd: root.drafts[index] || null
        readonly property var ss: root.screens[index] || null
        readonly property bool placed: Display.shows(dd)
        readonly property bool chosen: root.at === index
        readonly property var sz: dd ? Display.logical(dd) : ({
                w: 1,
                h: 1
            })
        readonly property var copies: dd ? root.drafts.filter(x => x.enabled && x.mirror === dd.name).map(x => root.wordOf(root.drafts.indexOf(x))) : []
        readonly property real tx: map.ox + (dd ? dd.x : 0) * map.k
        readonly property real ty: map.oy + (dd ? dd.y : 0) * map.k
        readonly property bool big: height > 70
        // On the wallpaper the words are white over a veil; on the
        // theme's face, in the theme's own ink.
        readonly property bool pictured: pic.status === Image.Ready
        readonly property color ink: pictured ? "white" : Theme.text
        readonly property color inkSoft: pictured ? Qt.rgba(1, 1, 1, 0.78) : Theme.subtext
        visible: placed
        width: Math.max(8, sz.w * map.k - 4)
        height: Math.max(8, sz.h * map.k - 4)
        z: mouse.drag.active ? 10 : chosen ? 2 : 1
        property bool ready: false
        Accessible.role: Accessible.ListItem
        Accessible.name: ss ? Display.screenTitle(ss) : ""

        // To its place on the render thread; at once the first time and
        // with reduced motion.
        function go() {
            if (mouse.drag.active)
                return;
            if (!ready || Theme.reducedMotion) {
                ax.stop();
                ay.stop();
                x = tx + 2;
                y = ty + 2;
                return;
            }
            ax.from = x;
            ax.to = tx + 2;
            ay.from = y;
            ay.to = ty + 2;
            ax.restart();
            ay.restart();
        }
        onTxChanged: go()
        onTyChanged: go()
        onPlacedChanged: {
            ready = false;
            go();
            ready = placed;
        }
        Component.onCompleted: {
            go();
            ready = true;
        }
        XAnimator {
            id: ax
            target: tile
            duration: Theme.motionSlow + 60
            easing.type: Theme.curve
        }
        YAnimator {
            id: ay
            target: tile
            duration: Theme.motionSlow + 60
            easing.type: Theme.curve
        }

        // Pressed, it gives a little; on the render thread.
        scale: mouse.pressed ? 0.97 : 1
        Behavior on scale {
            ScaleAnimator {
                duration: Theme.motionFast
                easing.type: Theme.curve
            }
        }

        Rectangle {
            id: face
            anchors.fill: parent
            radius: Theme.radiusSmall
            color: Theme.base
            clip: true
            // The desktop's own picture, decoded once, small.
            Image {
                id: pic
                anchors.fill: parent
                readonly property string picture: Appearance.wallpaper !== "" ? Appearance.wallpaper : Theme.wallpaper
                source: picture !== "" ? "file://" + picture : ""
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                sourceSize.width: 320
                visible: status === Image.Ready
            }
            // The theme's face under no picture: its accent, low and calm.
            Rectangle {
                anchors.fill: parent
                visible: pic.status !== Image.Ready
                gradient: Gradient {
                    GradientStop {
                        position: 0
                        color: Theme.base
                    }
                    GradientStop {
                        position: 1
                        color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.35)
                    }
                }
            }
            // The bar, as a thin strip on its edge.
            Rectangle {
                readonly property real thin: Math.max(3, Math.min(parent.width, parent.height) * 0.06)
                width: Ui.barVertical ? thin : parent.width
                height: Ui.barVertical ? parent.height : thin
                x: Ui.barEdge === "right" ? parent.width - width : 0
                y: Ui.barEdge === "bottom" ? parent.height - height : 0
                color: Theme.surface
                opacity: 0.92
            }
            // Words stay readable on any picture.
            Rectangle {
                anchors.fill: parent
                visible: tile.pictured
                color: Qt.rgba(0, 0, 0, tile.chosen ? 0.28 : 0.42)
            }
        }
        // The edge: the accent on the chosen screen.
        Rectangle {
            anchors.fill: parent
            radius: Theme.radiusSmall
            color: "transparent"
            border.width: tile.chosen ? 2 : 1
            border.color: tile.chosen ? Theme.accent : (tile.pictured ? Qt.rgba(1, 1, 1, 0.18) : Theme.border)
        }

        // The number, in the corner; large in the middle on a small tile.
        Rectangle {
            id: num
            x: Ui.barEdge === "left" ? Math.max(8, Math.min(tile.width, tile.height) * 0.06 + 6) : 8
            y: Ui.barOnTop ? Math.max(6, tile.height * 0.06 + 4) : 6
            width: 22
            height: 22
            radius: height / 2
            visible: tile.big
            color: tile.chosen ? Theme.accent : (tile.pictured ? Qt.rgba(1, 1, 1, 0.16) : Theme.raised)
            Label {
                anchors.centerIn: parent
                text: String(root.numbers[tile.dd ? tile.dd.name : ""] || "")
                small: true
                strong: true
                font.features: {
                    "tnum": 1
                }
                color: tile.chosen ? Theme.accentInk : tile.ink
            }
        }
        Label {
            anchors.centerIn: parent
            visible: !tile.big
            text: String(root.numbers[tile.dd ? tile.dd.name : ""] || "")
            strong: true
            color: tile.ink
        }
        // ADR 0337: the main screen's mark, at every screen's top right
        // corner: filled on the main one; a click on another makes it main.
        Rectangle {
            id: mainMark
            // Over the tile's own pointer area, so a click here never drags.
            z: 5
            readonly property bool isMain: tile.dd !== null && root.main === tile.dd.name
            visible: root.many && tile.width > 56 && tile.height > 40
            anchors.right: parent.right
            anchors.rightMargin: Ui.barEdge === "right" ? Math.max(6, Math.min(tile.width, tile.height) * 0.06 + 4) : 6
            y: Ui.barOnTop ? Math.max(6, tile.height * 0.06 + 4) : 6
            width: 24
            height: 24
            radius: height / 2
            color: isMain ? Theme.accent : markHover.hovered ? (tile.pictured ? Qt.rgba(1, 1, 1, 0.30) : Theme.surface) : (tile.pictured ? Qt.rgba(1, 1, 1, 0.14) : Qt.alpha(Theme.raised, 0.8))
            border.width: isMain ? 0 : 1
            border.color: tile.pictured ? Qt.rgba(1, 1, 1, 0.22) : Theme.border
            scale: markMouse.pressed ? 0.9 : 1
            Accessible.role: Accessible.Button
            Accessible.name: tile.ss ? (isMain ? Display.screenWord(tile.ss) + " is the main screen" : "Make " + Display.screenWord(tile.ss) + " the main screen") : ""
            Behavior on color {
                ColorAnimation {
                    duration: Theme.motionFast
                }
            }
            Behavior on scale {
                ScaleAnimator {
                    duration: Theme.motionFast
                    easing.type: Theme.curve
                }
            }
            Icon {
                anchors.centerIn: parent
                name: "home"
                size: 13
                color: mainMark.isMain ? Theme.base : (markHover.hovered ? tile.ink : tile.inkSoft)
            }
            HoverHandler {
                id: markHover
                cursorShape: mainMark.isMain ? Qt.ArrowCursor : Qt.PointingHandCursor
            }
            MouseArea {
                id: markMouse
                anchors.fill: parent
                anchors.margins: -4
                enabled: !mainMark.isMain && !root.trying
                onClicked: root.makeMain(tile.index)
            }
        }
        // Name, size and rate; what changes waits in the accent.
        Column {
            visible: tile.big
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 9
            anchors.bottomMargin: Ui.barEdge === "bottom" ? Math.max(8, tile.height * 0.06 + 6) : 8
            spacing: 0
            Label {
                width: parent.width
                text: tile.ss ? Display.screenWord(tile.ss) : ""
                strong: true
                color: tile.ink
            }
            Label {
                width: parent.width
                visible: tile.height > 78 && tile.copies.length > 0
                text: tile.copies.length > 0 ? "Also on " + tile.copies.join(", ") : ""
                small: true
                font.features: {
                    "tnum": 1
                }
                color: tile.ss && tile.dd && Display.differs(tile.ss, tile.dd) ? (tile.pictured ? (Theme.dark ? Qt.lighter(Theme.accent, 1.25) : "white") : Theme.accent) : tile.inkSoft
            }
        }

        // Its card (ADR 0337): a right click, or a click on the screen
        // already chosen.
        TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: root.openCard(tile.index)
        }
        MouseArea {
            id: mouse
            anchors.fill: parent
            hoverEnabled: true
            property bool wasChosen: false
            cursorShape: root.many && !root.trying ? (drag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.PointingHandCursor
            drag.target: root.many && !root.trying ? tile : null
            drag.threshold: 4
            // The rows' scrolling never takes a drag from a screen.
            preventStealing: true
            onPressed: {
                wasChosen = tile.chosen;
                root.pick(tile.index);
                map.forceActiveFocus();
                map.held = map.live;
            }
            onPositionChanged: {
                if (!drag.active)
                    return;
                map.ghostOf = tile.index;
                map.ghost = Display.snap(root.drafts, tile.index, Math.round((tile.x - 2 - map.ox) / map.k), Math.round((tile.y - 2 - map.oy) / map.k));
            }
            onReleased: {
                const moved = map.ghost !== null && map.ghostOf === tile.index;
                const lx = Math.round((tile.x - 2 - map.ox) / map.k), ly = Math.round((tile.y - 2 - map.oy) / map.k);
                map.ghost = null;
                map.ghostOf = -1;
                map.held = null;
                if (moved)
                    root.drop(tile.index, lx, ly);
                else if (wasChosen)
                    root.cardOpen ? root.closeCard() : root.openCard(tile.index);
                tile.go();
            }
            onCanceled: {
                map.ghost = null;
                map.ghostOf = -1;
                map.held = null;
                tile.go();
            }
        }
    }

    // One setting with all its choices as chips (ADR 0214), its name at
    // the start and the chips beside it. The chip in use has the accent
    // edge; the one chosen to try is filled. Left and Right move the
    // choice, Enter or a click on the chosen chip tries it.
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
        implicitHeight: Math.max(head.implicitHeight + (cr.note !== "" ? noteLabel.implicitHeight : 0), chips.implicitHeight) + 14
        Accessible.role: Accessible.ComboBox
        Accessible.name: title
        Accessible.description: cr.at >= 0 ? cr.options[cr.at][1] : ""
        Accessible.focusable: true
        Keys.onPressed: event => {
            const k = event.key;
            if (k === Qt.Key_Left || k === Qt.Key_H || k === Qt.Key_Right || k === Qt.Key_L) {
                const i = cr.at + ((k === Qt.Key_Left || k === Qt.Key_H) ? -1 : 1);
                if (i >= 0 && i < cr.options.length)
                    cr.picked(cr.options[i][0]);
                event.accepted = true;
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) {
                root.apply();
                event.accepted = true;
            }
        }
        Feel {
            selected: cr.selected
            anchors.topMargin: -1
            anchors.bottomMargin: 1
        }
        Column {
            id: headCol
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.topMargin: 12
            width: 112
            spacing: 1
            Label {
                id: head
                width: parent.width
                text: cr.title
                color: cr.selected ? Theme.text : Theme.subtext
            }
            Label {
                id: noteLabel
                width: parent.width
                visible: cr.note !== ""
                text: cr.note
                small: true
                font.features: {
                    "tnum": 1
                }
                color: Theme.muted
            }
        }
        // ADR 0337: every choice on one line. A chip is as wide as its
        // word; when the words do not fit, the chips share the line and
        // a word too long is cut short.
        RowLayout {
            id: chips
            anchors.left: headCol.right
            anchors.leftMargin: 8
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.topMargin: 6
            spacing: 6
            Repeater {
                model: cr.options
                Rectangle {
                    required property var modelData
                    readonly property bool isChosen: modelData[0] === cr.chosen
                    readonly property bool isInUse: modelData[0] === cr.inUse
                    // ADR 0287: the one in use is the accent pill (ADR 0286);
                    // one chosen to try wears the accent's edge on a quiet
                    // fill; the rest a hairline that brightens under the
                    // pointer.
                    readonly property bool pill: isChosen && isInUse
                    Layout.preferredWidth: cl.implicitWidth + 24
                    Layout.minimumWidth: 28
                    Layout.preferredHeight: 30
                    radius: Theme.radiusSmall
                    color: pill ? Theme.accent : isChosen ? Theme.accentSoft : chipHover.hovered ? Qt.alpha(Theme.raised, 0.9) : Qt.alpha(Theme.raised, 0.45)
                    gradient: pill ? pillFill : null
                    border.color: pill ? "transparent" : isChosen ? Theme.accent : isInUse ? Qt.alpha(Theme.accent, 0.55) : Qt.alpha(Theme.border, 0.9)
                    border.width: 1
                    Gradient {
                        id: pillFill
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0
                            color: Theme.accent
                        }
                        GradientStop {
                            position: 1
                            color: Qt.lighter(Theme.accent, 1.22)
                        }
                    }
                    scale: chipMouse.pressed ? 0.96 : 1
                    Behavior on color {
                        ColorAnimation {
                            duration: Theme.motionFast
                        }
                    }
                    Behavior on scale {
                        ScaleAnimator {
                            duration: Theme.motionFast
                            easing.type: Theme.curve
                        }
                    }
                    HoverHandler {
                        id: chipHover
                    }
                    Label {
                        id: cl
                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, parent.width - 12)
                        horizontalAlignment: Text.AlignHCenter
                        elide: Text.ElideRight
                        text: parent.modelData[1]
                        small: true
                        font.features: {
                            "tnum": 1
                        }
                        strong: parent.isChosen
                        color: parent.pill ? Theme.base : parent.isChosen ? Theme.accent : chipHover.hovered ? Theme.text : Theme.subtext
                    }
                    MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            cr.forceActiveFocus();
                            if (parent.isChosen)
                                root.apply();
                            else
                                cr.picked(parent.modelData[0]);
                        }
                    }
                }
            }
            // The chips stay at the start; the rest of the line is room.
            Item {
                Layout.fillWidth: true
            }
        }
    }
}
