import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import Quickshell.Widgets
import qs.services
import qs.components
import "../services/Notify.js" as Notify
import "../services/BarOrder.js" as BarOrder
import "../services/LayoutsLogic.js" as LayoutsLogic

// The bar (ADR 0187): one square strip along an edge of the screen, the
// bottom unless moved (ADR 0191, 0282: any of the four). Its cells sit in
// three zones, the start, the centre and the end (BarOrder.js): what you
// work in, the time, the machine, each cell its own panel (Wi-Fi opens
// Wi-Fi, never a list of everything). Drag a cell along the bar to put it
// anywhere, the clock or the workspaces included; the others make room as
// it moves, so where it lands is seen before letting go. Drag the bar by
// an empty part of it to another edge. Every panel also has its key
// (services/Shortcuts.qml). Nothing here ever opens a file or a terminal:
// settings live in panels.
//
// Its layer keeps the name "simurvan-island" and its handoff step the name
// "island": shell-watch and the desktop's cover look for them (ADR 0036,
// ADR 0074).
PanelWindow {
    id: win
    // A calm bar (ADR 0192): at rest only what matters now; bar mode
    // (SUPER+X) unfolds every cell with its letter.
    readonly property bool full: Ui.barMode
    required property var modelData
    screen: modelData

    readonly property int thickness: Ui.barThickness
    // Kept for what reads the bar's size by this name.
    readonly property int barHeight: thickness
    readonly property bool vertical: Ui.barVertical
    // Its look (ADR 0377): Strip, Float, Island, Capsule or Bare. Float,
    // Island and Capsule stand `inset` off the edge and its corners, their
    // ends curved by `curve`; Bare draws no strip and puts a shade under
    // its text and icons, so they read on any wallpaper.
    readonly property string look: Ui.barStyle
    readonly property int inset: Ui.barInset
    readonly property real curve: BarOrder.curve(look, thickness)
    readonly property bool shaded: look === "bare"
    readonly property color shade: shaded ? (Theme.dark ? Qt.rgba(0, 0, 0, 0.7) : Qt.rgba(1, 1, 1, 0.75)) : "transparent"
    readonly property int textStyle: shaded ? Text.Raised : Text.Normal

    anchors.top: Ui.barEdge !== "bottom"
    anchors.bottom: Ui.barEdge !== "top"
    anchors.left: Ui.barEdge !== "right"
    anchors.right: Ui.barEdge !== "left"
    implicitHeight: vertical ? 0 : thickness + inset
    implicitWidth: vertical ? thickness + inset : 0
    exclusiveZone: thickness + inset
    color: "transparent"
    WlrLayershell.namespace: "simurvan-island"
    WlrLayershell.layer: WlrLayer.Top
    // Bar mode (ADR 0190): the bar on the screen in use holds the keyboard.
    readonly property bool here: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === screenName
    readonly property bool keyed: Ui.barMode && here
    WlrLayershell.keyboardFocus: keyed ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    // ADR 0074: the bar is on this screen (the desktop's cover waits for
    // it on every screen): once its window has swapped its first frame,
    // never when it is only made (audit UI-14).
    FirstFrame { onDrawn: Ui.handoffScreen("island") }
    // tests/bar_start_test.sh (SIMURVAN_PERF=1, ADR 0333): when the bar's
    // first frame is on the screen.
    PerfProbe { name: "bar"; armed: true }

    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker { objects: [win.sink] }
    readonly property string screenName: modelData ? modelData.name : ""
    readonly property real screenWidth: modelData ? modelData.width : 1920
    readonly property real screenHeight: modelData ? modelData.height : 1080

    // ---------------------------------------------------- bar mode
    // Every cell that answers to a letter, in the order drawn.
    function cells() {
        const out = [];
        const take = c => { if (c && c.letter !== undefined && c.letter !== "" && c.visible) out.push(c); };
        for (const z of BarOrder.zones) {
            for (const id of Ui.barOrder[z]) {
                const s = slots[id];
                if (!s || !s.item) continue;
                take(s.item.item !== undefined && s.item.item !== null ? s.item.item : s.item);
            }
        }
        return out;
    }
    property int selected: -1
    onSelectedChanged: { const all = cells(); for (let i = 0; i < all.length; i++) all[i].selected = i === selected; }
    onKeyedChanged: { selected = -1; if (keyed) keys.forceActiveFocus(); }
    function run(c) {
        if (!c) return;
        // A cell may act otherwise for the keys (the Shelf's mark opens it
        // with the keyboard, ADR 0341).
        if (c.keyActivate !== undefined) c.keyActivate();
        else c.activate();
        if (!c.stays || c.page !== "") Ui.barMode = false;
    }
    Item {
        id: keys
        focus: win.keyed
        Keys.onPressed: event => {
            Ui.key(event);
            const all = win.cells();
            const k = event.key;
            const arrows = {};
            arrows[Qt.Key_Up] = "top";
            arrows[Qt.Key_Down] = "bottom";
            arrows[Qt.Key_Left] = "left";
            arrows[Qt.Key_Right] = "right";
            if (k === Qt.Key_Escape || (k === Qt.Key_X && (event.modifiers & Qt.MetaModifier))) {
                Ui.barMode = false;
            } else if (arrows[k] !== undefined && (event.modifiers & Qt.ShiftModifier)) {
                // Shift+arrow: the bar to that edge (ADR 0191, 0282).
                Ui.setBarEdge(arrows[k]);
            } else if (k === Qt.Key_Left || k === Qt.Key_Right || k === Qt.Key_Up || k === Qt.Key_Down || k === Qt.Key_Tab || k === Qt.Key_Backtab) {
                const step = (k === Qt.Key_Left || k === Qt.Key_Up || k === Qt.Key_Backtab) ? -1 : 1;
                win.selected = (win.selected < 0 ? (step > 0 ? -1 : all.length) : win.selected) + step;
                win.selected = (win.selected + all.length) % all.length;
            } else if (k === Qt.Key_Return || k === Qt.Key_Enter) {
                win.run(all[win.selected]);
            } else if (k === Qt.Key_Space) {
                Ui.barMode = false;
                Ui.launcher();
            } else if (k >= Qt.Key_1 && k <= Qt.Key_9) {
                Ui.barMode = false;
                Hypr.focusWorkspace(k - Qt.Key_0);
            } else if (event.text !== "") {
                const L = event.text.toUpperCase();
                // Shift+K: the Keyboard panel rather than the next layout.
                if (L === "K" && (event.modifiers & Qt.ShiftModifier)) { Ui.open("keyboard"); }
                else win.run(all.find(c => c.letter === L));
            }
            event.accepted = true;
        }
    }

    // What the keys do, beside the clock while bar mode is on.
    PopupWindow {
        anchor.item: slots.clock || null
        anchor.edges: Ui.barInward
        anchor.gravity: Ui.barInward
        anchor.margins.top: Ui.barGapY(8)
        anchor.margins.left: Ui.barGapX(8)
        visible: win.keyed && slots.clock !== undefined
        color: "transparent"
        implicitWidth: modeHints.implicitWidth + 24
        implicitHeight: 38
        Rectangle {
            anchors.fill: parent
            color: Theme.surface
            border.color: Theme.accent
            border.width: Theme.borderWidth
            Row {
                id: modeHints
                anchors.centerIn: parent
                spacing: 14
                Repeater {
                    model: [["A–Z", "The cell's letter"], ["←→", "Move"], ["Enter", "Run"], ["1–9", "Workspace"], ["Space", "Menu"], ["Shift+arrows", "Move the bar"], ["Esc", "Leave"]]
                    Row {
                        required property var modelData
                        spacing: 5
                        Rectangle {
                            width: hk.implicitWidth + 12
                            height: 20
                            color: Theme.raised
                            border.color: Theme.border
                            border.width: Theme.borderWidth
                            Label { id: hk; anchors.centerIn: parent; text: modelData[0]; font.pixelSize: 11; color: Theme.accent }
                        }
                        Label { anchors.verticalCenter: parent.verticalCenter; text: modelData[1]; small: true; color: Theme.subtext }
                    }
                }
            }
        }
    }

    // ------------------------------------------------ the Shelf (ADR 0341)
    // Open on this screen: by the pointer resting on its mark, a click, or
    // SUPER+Comma. Opened by the pointer it closes a moment after the
    // pointer has left both the mark and the shelf; opened by the key it
    // holds the keyboard until Esc, a tool or a click elsewhere.
    readonly property bool shelfHere: Ui.shelfOpen && Ui.shelfScreen === win.screenName
    readonly property bool markHovered: slots.shelf !== undefined && slots.shelf.item !== null && slots.shelf.item.hovered
    readonly property bool shelfHot: win.markHovered || shelfPointer.hovered
    property bool shelfHeld: false
    onMarkHoveredChanged: if (!win.markHovered) win.shelfHeld = false
    Timer {
        id: shelfOpenLater
        interval: 140
        running: win.markHovered && !win.shelfHeld && !Ui.shelfOpen && !Ui.barMode && !Ui.launcherOpen
        onTriggered: Ui.openShelf(win.screenName, false)
    }
    Timer {
        id: shelfCloseLater
        interval: 380
        running: win.shelfHere && !Ui.shelfByKey && !win.shelfHot
        onTriggered: Ui.closeShelf()
    }
    // Its own layer over the screen, never a popup: a popup's keyboard grab
    // needs a click of ours to start from, and a key bound to the
    // compositor gives it none. Placed over the mark, on the bar's inner
    // side, inside the screen.
    readonly property point markAt: {
        const m = slots.shelf;
        if (!m || !win.shelfHere)
            return Qt.point(0, 0);
        const p = m.mapToItem(null, m.width / 2, m.height / 2);
        return Qt.point(p.x, p.y);
    }
    // Opened by the key it holds the keyboard, so a click anywhere else
    // closes it (and lets the keyboard go): a clear layer under the shelf
    // over every screen (each bar its own), only while it is open by the
    // key, so a click on another screen lets it go too.
    PanelWindow {
        id: shelfAway
        screen: win.modelData
        visible: Ui.shelfOpen && Ui.shelfByKey
        color: "transparent"
        anchors.top: true
        anchors.bottom: true
        anchors.left: true
        anchors.right: true
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "simurvan-shelf-away"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onPressed: Ui.closeShelf()
        }
    }
    PanelWindow {
        id: shelfWindow
        screen: win.modelData
        visible: win.shelfHere && slots.shelf !== undefined
        color: "transparent"
        anchors.top: Ui.barEdge !== "bottom"
        anchors.bottom: Ui.barEdge === "bottom"
        anchors.left: Ui.barEdge !== "right"
        anchors.right: Ui.barEdge === "right"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: 0
        implicitWidth: shelf.implicitWidth
        implicitHeight: shelf.implicitHeight
        margins.left: win.vertical ? 6 : Math.max(8, Math.min(win.width - shelf.implicitWidth - 8, win.markAt.x - shelf.implicitWidth / 2))
        margins.right: win.vertical ? 6 : 0
        margins.top: win.vertical ? Math.max(8, Math.min(win.height - shelf.implicitHeight - 8, win.markAt.y - shelf.implicitHeight / 2)) : 6
        margins.bottom: win.vertical ? 0 : 6
        WlrLayershell.namespace: "simurvan-shelf"
        // One layer above its click-away layer (Top), so the shelf is on
        // top of it whichever was mapped first: opened by the pointer and
        // then handed to the keys, the click-away layer maps last.
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: Ui.shelfByKey ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        onVisibleChanged: if (visible) {
            shelf.keysShown = Ui.shelfByKey;
            shelf.at = 0;
            if (Ui.shelfByKey)
                shelf.forceActiveFocus();
        }
        // Opened by the pointer, then SUPER+Comma: the keys take it over
        // in place, ring and name shown at once.
        Connections {
            target: Ui
            function onShelfByKeyChanged() {
                if (!shelfWindow.visible || !Ui.shelfByKey) return;
                shelf.keysShown = true;
                shelf.forceActiveFocus();
            }
        }
        HoverHandler { id: shelfPointer }
        Shelf {
            id: shelf
            anchors.fill: parent
            screenName: win.screenName
            focus: Ui.shelfByKey
            onDone: Ui.closeShelf()
        }
    }

    // ------------------------------------------- moving the bar (ADR 0282)
    // Drag the bar by an empty part of it: a ghost of the bar shows on the
    // edge nearest the pointer, and letting go moves it there. Some
    // compositors keep sending the pointer to the bar while a button is
    // held (the bar's own MouseArea follows it then); others send it to
    // whatever is under it, so the ghost is a window over the whole screen
    // that follows the pointer itself. Either way the drag ends where it is
    // let go: the bar's release, the first move with the button up, or a
    // click. Esc puts it back.
    QtObject {
        id: barDrag
        property bool active: false
        property string target: Ui.barEdge
        // The button is still down, as the ghost last saw it.
        property bool held: true
        function begin() {
            target = Ui.barEdge;
            held = true;
            active = true;
        }
        function commit() {
            if (!active) return;
            active = false;
            Ui.setBarEdge(target);
        }
        function cancel() { active = false; }
    }
    // The bar's own corner on the screen, for a point on the bar to say
    // where it is on the screen.
    function screenPoint(x, y) {
        // The window's corner, then the bar's own place in it (ADR 0377).
        const ox = (Ui.barEdge === "right" ? win.screenWidth - win.thickness - win.inset : 0) + bar.x;
        const oy = (Ui.barEdge === "bottom" ? win.screenHeight - win.thickness - win.inset : 0) + bar.y;
        return Qt.point(ox + x, oy + y);
    }

    PanelWindow {
        id: ghost
        screen: win.modelData
        visible: barDrag.active
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; bottom: true; left: true; right: true }
        WlrLayershell.namespace: "simurvan-bar-ghost"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: barDrag.active ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        readonly property string at: barDrag.target
        readonly property bool side: at === "left" || at === "right"
        // A dim over the screen, so the ghost reads as a choice.
        Rectangle {
            anchors.fill: parent
            color: Qt.rgba(0, 0, 0, Theme.dark ? 0.18 : 0.10)
        }
        Rectangle {
            id: ghostBar
            x: ghost.at === "right" ? parent.width - width : 0
            y: ghost.at === "bottom" ? parent.height - height : 0
            width: ghost.side ? win.thickness : parent.width
            height: ghost.side ? parent.height : win.thickness
            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.20)
            border.color: Theme.accent
            border.width: 2
            antialiasing: false
        }
        Rectangle {
            readonly property int room: win.thickness + 16
            x: ghost.at === "left" ? room : ghost.at === "right" ? parent.width - width - room : Math.round((parent.width - width) / 2)
            y: ghost.at === "top" ? room : ghost.at === "bottom" ? parent.height - height - room : Math.round((parent.height - height) / 2)
            width: ghostText.implicitWidth + 28
            height: 34
            color: Theme.surface
            border.color: Theme.accent
            border.width: Theme.borderWidth
            Label {
                id: ghostText
                anchors.centerIn: parent
                text: ghost.at === Ui.barEdge ? "Drag to an edge to move the bar · Esc: stay" : "Let go: the bar moves to the " + ghost.at
                color: Theme.text
            }
        }
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            onPositionChanged: m => {
                barDrag.target = BarOrder.edgeAt(m.x, m.y, width, height);
                // The button came up where this window could not see it.
                if (barDrag.held && !(m.buttons & Qt.LeftButton)) {
                    barDrag.held = false;
                    barDrag.commit();
                }
            }
            onPressed: m => {
                if (m.button === Qt.RightButton) barDrag.cancel();
                else {
                    barDrag.target = BarOrder.edgeAt(m.x, m.y, width, height);
                    barDrag.commit();
                }
            }
        }
        Item {
            focus: barDrag.active
            Keys.onEscapePressed: barDrag.cancel()
        }
    }

    // ----------------------------------------------------------- the bar
    Rectangle {
        id: bar
        anchors.fill: parent
        // Off the edge and the corners by `inset`, never on the desktop's
        // side (ADR 0377).
        anchors.topMargin: Ui.barEdge === "bottom" ? 0 : win.inset
        anchors.bottomMargin: Ui.barEdge === "top" ? 0 : win.inset
        anchors.leftMargin: Ui.barEdge === "right" ? 0 : win.inset
        anchors.rightMargin: Ui.barEdge === "left" ? 0 : win.inset
        // Glass (ADR 0371): a little see-through, the desktop blurred
        // behind it by the compositor (the island's layer rule). Strip and
        // Float are one surface; Island and Capsule draw their pieces
        // (below); Bare none.
        color: win.look === "strip" || win.look === "float" ? Appearance.glassy(Theme.surface) : "transparent"
        radius: win.look === "float" ? win.curve : 0
        border.width: win.look === "float" ? 1 : 0
        border.color: Theme.border

        MouseArea {
            id: drag
            anchors.fill: parent
            // A middle click on the bar's empty part: its next look
            // (ADR 0377); a cell's own middle click stays the cell's.
            acceptedButtons: Qt.LeftButton | Qt.MiddleButton
            preventStealing: true
            cursorShape: barDrag.active ? Qt.ClosedHandCursor : Qt.ArrowCursor
            property point start: Qt.point(0, 0)
            onPressed: m => { start = win.screenPoint(m.x, m.y); }
            // Only where no cell is: the launcher, the workspaces and the
            // layout glyph take the left button alone, so their middle
            // click falls through to here (review on #462).
            onClicked: m => {
                if (m.button === Qt.MiddleButton && !win.cellUnder(this, m.x, m.y)) Ui.nextBarStyle();
            }
            onPositionChanged: m => {
                if (!pressed || !(pressedButtons & Qt.LeftButton)) return;
                const p = win.screenPoint(m.x, m.y);
                if (!barDrag.active && Math.hypot(p.x - start.x, p.y - start.y) > 10) barDrag.begin();
                if (barDrag.active) barDrag.target = BarOrder.edgeAt(p.x, p.y, win.screenWidth, win.screenHeight);
            }
            // A click on the bar's empty part closes the open panel (its
            // window lets the bar's clicks through, ADR 0256).
            onReleased: m => {
                if (m.button === Qt.MiddleButton) return;
                if (barDrag.active) barDrag.commit();
                else if (Ui.page !== "") Ui.close();
            }
            // Canceled when the pointer went to the ghost: the ghost
            // finishes the drag.
        }

        WheelHandler {
            enabled: win.overflow > 0
            onWheel: event => {
                win.scroll = Math.max(0, Math.min(win.overflow, win.scroll - event.angleDelta.y / 2));
                win.relayout();
            }
        }

        // The hairline on the desktop's side: the strip's one edge.
        Rectangle {
            visible: win.look === "strip"
            x: Ui.barEdge === "left" ? parent.width - width : 0
            y: Ui.barEdge === "top" ? parent.height - height : 0
            width: win.vertical ? Theme.borderWidth : parent.width
            height: win.vertical ? parent.height : Theme.borderWidth
            color: Theme.border
        }

        // Island's three pieces and Capsule's one (ADR 0377): behind the
        // cells, each as long as the cells it holds, its ends curved.
        Repeater {
            model: win.look === "island" ? BarOrder.zones : win.look === "capsule" ? ["all"] : []
            Rectangle {
                required property string modelData
                readonly property var run: win.runs[modelData] || null
                visible: run !== null
                x: win.vertical ? 0 : (run ? run.from : 0)
                y: win.vertical ? (run ? run.from : 0) : 0
                width: win.vertical ? bar.width : (run ? run.to - run.from : 0)
                height: win.vertical ? (run ? run.to - run.from : 0) : bar.height
                radius: win.curve
                color: Appearance.glassy(Theme.surface)
                border.width: 1
                border.color: Theme.border
            }
        }

        // ------------------------------------------- the cells (ADR 0282)
        // Each cell is made once and placed by layout(): along the bar,
        // zone by zone, in Ui.barOrder (or, while one is dragged, the order
        // it would make). Moving one slides the others to their new places.
        Repeater {
            model: [].concat(BarOrder.defaults.start, BarOrder.defaults.center, BarOrder.defaults.end)
            Loader {
                id: slot
                required property string modelData
                readonly property string cellId: modelData
                sourceComponent: win.kinds[modelData] || null
                // Shown when the cell shows itself; the slot is always
                // visible, so the cell's own `visible` reads its own wish
                // (a hidden parent would hide it for good, ADR 0263).
                readonly property bool shown: item !== null && item.visible
                // The cell's own size; nothing where it is hidden, so it
                // never takes a click meant for another.
                width: shown ? item.implicitWidth : 0
                height: shown ? item.implicitHeight : 0
                readonly property bool lifted: win.cellDrag.cell === cellId
                z: lifted ? 10 : 0
                opacity: lifted ? 0.92 : 1
                // Its place along the bar, in whole pixels. While cells are
                // moved it slides there on the render thread (ADR 0256);
                // otherwise it is simply there.
                property real place: 0
                function moveTo(p, slide) {
                    place = p;
                    slideX.stop();
                    slideY.stop();
                    const along = win.vertical ? slideY : slideX;
                    if (win.vertical) x = 0;
                    else y = 0;
                    const now = win.vertical ? y : x;
                    if (slide && !Theme.reducedMotion && now !== p) {
                        along.from = now;
                        along.to = p;
                        along.start();
                    } else {
                        if (win.vertical) y = p;
                        else x = p;
                        report();
                    }
                }
                // The cell's panel opens over (or beside) where the cell
                // is now: it is told whenever the slot comes to rest.
                function report() {
                    const c = item && item.report !== undefined ? item : (item && item.item && item.item.report !== undefined ? item.item : null);
                    if (c) Qt.callLater(c.report);
                }
                XAnimator { id: slideX; target: slot; duration: Theme.motion; easing.type: Theme.curve; onFinished: slot.report() }
                YAnimator { id: slideY; target: slot; duration: Theme.motion; easing.type: Theme.curve; onFinished: slot.report() }
                onShownChanged: win.relayout()
                onWidthChanged: win.relayout()
                onHeightChanged: win.relayout()
                Component.onCompleted: { win.slots[cellId] = slot; win.slotsChanged(); win.relayout(); }

                // Picked up: on the bar's surface with the accent's line, so
                // it reads as held over the others.
                Rectangle {
                    anchors.fill: parent
                    z: -1
                    visible: slot.lifted
                    color: Theme.raised
                    border.color: Theme.accent
                    border.width: Theme.borderWidth
                    antialiasing: false
                }
                // Drag the cell along the bar to move it (ADR 0282). The
                // cell's own click still works: the drag starts only past
                // the system's drag distance.
                DragHandler {
                    id: mover
                    target: null
                    // In bar mode too, where the cells shown only then
                    // can be moved.
                    enabled: !barDrag.active
                    xAxis.enabled: !win.vertical
                    yAxis.enabled: win.vertical
                    cursorShape: Qt.ClosedHandCursor
                    onActiveChanged: active ? win.lift(slot.cellId, centroid.scenePosition) : win.drop()
                    onCentroidChanged: if (active) win.carry(centroid.scenePosition)
                    onCanceled: win.drop()
                }
            }
        }

        // Where the dragged cell will land: its place, outlined.
        Rectangle {
            id: gap
            visible: win.cellDrag.cell !== ""
            x: win.vertical ? 2 : win.cellDrag.gapStart
            y: win.vertical ? win.cellDrag.gapStart : 2
            width: win.vertical ? parent.width - 4 : win.cellDrag.gapLength
            height: win.vertical ? win.cellDrag.gapLength : parent.height - 4
            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.10)
            border.color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.7)
            border.width: 1
            antialiasing: false
        }
    }

    // How far the cells run past the bar's length, and how far the wheel
    // has scrolled them (only when they do not fit).
    property real overflow: 0
    property real scroll: 0
    // The cells by id (filled as they are made).
    property var slots: ({})
    // Whether a shown cell is under the point (`from`'s coordinates).
    function cellUnder(from, x, y) {
        for (const k in win.slots) {
            const c = win.slots[k];
            if (!c || !c.shown) continue;
            const p = from.mapToItem(c, x, y);
            if (p.x >= 0 && p.y >= 0 && p.x < c.width && p.y < c.height) return true;
        }
        return false;
    }
    // Where Island's pieces and Capsule's one run along the bar (ADR 0377).
    property var runs: ({})
    // Kept inside the bar (a scrolled run never paints into the inset),
    // and, while cells slide to new places, the union of where a piece was
    // and where it goes, so no cell is ever outside its piece; the slide's
    // end lays it out again at its own size (review on #462).
    function measure(order, at) {
        const length = win.vertical ? bar.height : bar.width;
        const next = win.look === "capsule" ? { all: BarOrder.span(at) } : win.look === "island" ? BarOrder.pieces(order, at) : {};
        win.runs = BarOrder.settleRuns(win.sliding ? win.runs : {}, next, length);
    }
    // Cells slide to their places while one is moved and just after.
    property bool sliding: false
    Timer {
        id: settle
        interval: Theme.motion + 60
        onTriggered: {
            win.sliding = false;
            win.relayout();
        }
    }

    // The cell being dragged, the order it would make, and its gap.
    property QtObject cellDrag: QtObject {
        property string cell: ""
        property var order: null
        // Where in the cell the pointer took it, along the bar.
        property real grip: 0
        property real gapStart: 0
        property real gapLength: 0
    }
    function along(p) { return win.vertical ? p.y : p.x; }
    function lift(id, p) {
        const s = slots[id];
        if (!s) return;
        cellDrag.grip = along(p) - s.place;
        cellDrag.order = Ui.barOrder;
        cellDrag.cell = id;
        sliding = true;
        carry(p);
    }
    function carry(p) {
        const id = cellDrag.cell;
        const s = slots[id];
        if (!s) return;
        const length = win.vertical ? bar.height : bar.width;
        const size = win.vertical ? s.height : s.width;
        const pos = along(p);
        // The cell follows the pointer, kept on the bar.
        s.moveTo(Math.round(Math.max(0, Math.min(length - size, pos - cellDrag.grip))), false);
        // Where it would land among the others, as they stand without it.
        const rest = BarOrder.move(Ui.barOrder, id, "end", "");
        rest.end.pop();
        const here = places(rest);
        const shownCells = [];
        for (const z of BarOrder.zones)
            for (const other of rest[z])
                if (here[other]) shownCells.push({ id: other, zone: z, start: here[other].start, end: here[other].start + here[other].size });
        const slot = BarOrder.slotAt(shownCells, { start: 0, center: length / 2, end: length }, pos - cellDrag.grip + size / 2);
        if (!slot) return;
        const next = BarOrder.move(Ui.barOrder, id, slot.zone, slot.before);
        cellDrag.order = next;
        const at = places(next);
        if (at[id]) { cellDrag.gapStart = at[id].start; cellDrag.gapLength = at[id].size; }
        apply(at, id);
        measure(next, at);
    }
    function drop() {
        const id = cellDrag.cell;
        if (id === "") return;
        const order = cellDrag.order;
        cellDrag.cell = "";
        if (order) {
            const zone = BarOrder.zoneOf(order, id);
            const list = order[zone];
            const i = list.indexOf(id);
            Ui.moveBarCell(id, zone, i + 1 < list.length ? list[i + 1] : "");
        }
        settle.restart();
        relayout();
    }

    // Each shown cell's start and size along the bar for an order
    // (BarOrder.layout). Only the bar's own order (`real`) sets how far
    // the cells run past the bar and clamps the wheel's scroll; a trial
    // order while a cell is carried reads them and changes nothing.
    function places(order, real) {
        const sizes = {};
        for (const id in slots) {
            const s = slots[id];
            if (s && s.shown) sizes[id] = win.vertical ? s.height : s.width;
        }
        // The clock's middle is the bar's middle (ADR 0353); Capsule packs
        // every cell together in the middle (ADR 0377).
        const length = win.vertical ? bar.height : bar.width;
        const r = win.look === "capsule" ? BarOrder.packed(order, sizes, length, win.scroll) : BarOrder.layout(order, sizes, length, win.scroll, "clock");
        if (real) {
            win.overflow = r.overflow;
            if (win.scroll > r.overflow) win.scroll = r.overflow;
        }
        return r.places;
    }
    function apply(at, except) {
        for (const id in slots) {
            if (id === except || !at[id]) continue;
            slots[id].moveTo(at[id].start, win.sliding);
        }
    }
    function relayout() { Qt.callLater(win.layoutNow); }
    function layoutNow() {
        if (cellDrag.cell !== "") return;
        const at = places(Ui.barOrder, true);
        apply(at, "");
        measure(Ui.barOrder, at);
    }
    Connections {
        target: Ui
        function onBarOrderChanged() { win.relayout(); }
        function onBarEdgeChanged() { win.sliding = false; win.relayout(); }
        function onBarStyleChanged() { win.sliding = false; win.relayout(); }
    }
    Connections {
        target: bar
        function onWidthChanged() { win.relayout(); }
        function onHeightChanged() { win.relayout(); }
    }

    // ------------------------------------------------------ the cells
    readonly property var kinds: ({
        launcher: launcherKind,
        workspaces: workspacesKind,
        project: projectKind,
        window: windowKind,
        focus: focusKind,
        clock: clockKind,
        media: mediaKind,
        notifications: notificationsKind,
        shelf: shelfKind,
        dnd: dndKind,
        night: nightKind,
        awake: awakeKind,
        mic: micKind,
        shot: shotKind,
        record: recordKind,
        tray: trayKind,
        keyboard: keyboardKind,
        display: displayKind,
        sound: soundKind,
        bluetooth: bluetoothKind,
        wifi: wifiKind,
        battery: batteryKind,
        updates: updatesKind
    })

    // The launcher: the Simurgh in the theme's accent (ADR 0239),
    // answering like every cell (ADR 0256, 0367): a plain fill when
    // pointed at, tinted with the accent while the menu is open on this
    // screen, and no line.
    Component {
        id: launcherKind
        Item {
            implicitWidth: win.thickness
            implicitHeight: win.thickness
            Accessible.role: Accessible.Button
            Accessible.name: "Launcher"
            Accessible.onPressAction: Ui.launcher()
            CellFace {
                hovered: launchHover.hovered && !Ui.keysShown
                pressed: launchMouse.pressed
                open: Ui.launcherOpen && win.here
                press: launchMark
            }
            HoverHandler { id: launchHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor; onPointChanged: if (hovered) Ui.pointerMoved(launchHover.point.scenePosition) }
            SimurghMark { id: launchMark; anchors.centerIn: parent; size: Math.round(win.thickness * 0.65); color: Theme.accent; shade: win.shade }
            MouseArea { id: launchMouse; anchors.fill: parent; onClicked: Ui.launcher() }
        }
    }

    // Workspaces: numbered squares, 1..5 at least (more when used), in a
    // row, or a column on a side.
    Component {
        id: workspacesKind
        Item {
            implicitWidth: win.vertical ? win.thickness : dots.implicitWidth + 16
            implicitHeight: win.vertical ? dots.implicitHeight + 16 : win.thickness
            Grid {
                id: dots
                anchors.centerIn: parent
                rows: win.vertical ? -1 : 1
                columns: win.vertical ? 1 : -1
                spacing: 4
                horizontalItemAlignment: Grid.AlignHCenter
                verticalItemAlignment: Grid.AlignVCenter
                Repeater {
                    model: {
                        // The bar section: how many squares at least and at most.
                        const lo = Layers.bar.workspaces_min || 5;
                        const hi = Layers.bar.workspaces_max || 10;
                        const used = Hyprland.workspaces.values.filter(w => w.id > 0);
                        const max = Math.max(lo, ...used.map(w => w.id));
                        return Array.from({ length: Math.min(max, hi) }, (_, i) => i + 1);
                    }
                    Rectangle {
                        id: square
                        required property int modelData
                        readonly property var ws: Hyprland.workspaces.values.find(w => w.id === modelData)
                        readonly property bool active: !!(Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.id === modelData)
                        readonly property bool used: !!(ws && ws.toplevels.values.length > 0)
                        // The apps on it, up to three icons, beside its
                        // number; not on a side, where the bar is narrow.
                        readonly property var apps: {
                            if (!ws || !win.full || win.vertical) return [];
                            const ids = [];
                            for (const t of ws.toplevels.values) {
                                const id = t.wayland ? t.wayland.appId : ((t.lastIpcObject || {}).class || "");
                                if (id !== "" && ids.indexOf(id) < 0) ids.push(id);
                            }
                            return ids.slice(0, 3);
                        }
                        width: apps.length > 0 ? wsRow.implicitWidth + 12 : 22
                        height: 22
                        radius: Theme.radiusSmall
                        // Pointed at: the cells' wash, at once (ADR 0256).
                        color: active ? Theme.accent : (wsHover.hovered && !Ui.keysShown ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06) : "transparent")
                        border.color: active ? Theme.accent : (used ? Theme.border : "transparent")
                        border.width: Theme.borderWidth
                        // For a screen reader (audit UI-6): a square says nothing there.
                        Accessible.role: Accessible.Button
                        Accessible.name: "Workspace " + modelData + (active ? ", current" : "")
                        Accessible.onPressAction: Hypr.focusWorkspace(modelData)
                        Row {
                            id: wsRow
                            anchors.centerIn: parent
                            spacing: 5
                            Text {
                                style: win.textStyle
                                styleColor: win.shade
                                anchors.verticalCenter: parent.verticalCenter
                                text: square.modelData
                                font.family: Theme.font
                                font.features: { "tnum": 1 }
                                font.pixelSize: 11
                                font.weight: square.active ? Font.Bold : Font.Medium
                                color: square.active ? Theme.accentInk : (square.used || win.shaded ? Theme.text : Theme.muted)
                            }
                            Repeater {
                                model: square.apps
                                IconImage {
                                    required property string modelData
                                    anchors.verticalCenter: parent.verticalCenter
                                    implicitSize: 14
                                    readonly property var entry: DesktopEntries.heuristicLookup(modelData)
                                    source: Quickshell.iconPath(entry && entry.icon ? entry.icon : modelData, "application-x-executable")
                                }
                            }
                        }
                        HoverHandler { id: wsHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor; onPointChanged: if (hovered) Ui.pointerMoved(wsHover.point.scenePosition) }
                        MouseArea { anchors.fill: parent; onClicked: { Ui.close(); Hypr.focusWorkspace(square.modelData); } }
                    }
                }
                // ADR 0370: this screen's workspace layout, a quiet mono
                // glyph after the numbers; "Show on bar" (the Layouts
                // page) says when. A click opens the layout switch.
                Item {
                    id: layoutGlyph
                    readonly property var mon: Hyprland.monitors.values.find(m => m.name === win.screenName) || null
                    readonly property int wsId: mon && mon.activeWorkspace ? mon.activeWorkspace.id : Layouts.focusedId
                    readonly property string layout: Layouts.pickOf(wsId)
                    // Scroll: where the focus is on the tape, one dot a
                    // column (up to five). Stack: which window of how many.
                    // Not on a side, where the bar is narrow.
                    readonly property var tapeDots: layout === "scroll" && !win.vertical ? LayoutsLogic.dots(LayoutsLogic.tape(Layouts.windows, wsId, Layouts.activeAddress)) : []
                    readonly property string stackCount: layout === "stack" && !win.vertical ? LayoutsLogic.stackText(Layouts.windows, wsId, Layouts.activeAddress) : ""
                    visible: Layouts.showsOn(mon, layout)
                    width: glyphRow.implicitWidth + (tapeDots.length > 0 || stackCount !== "" ? 10 : 0)
                    height: 22
                    Accessible.role: Accessible.Button
                    Accessible.name: "Layout: " + Layouts.title(layout) + (stackCount !== "" ? ", window " + stackCount.replace(" / ", " of ") : "") + ". Switch layout"
                    Accessible.onPressAction: Layouts.openFromBar(layoutGlyph.wsId)
                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusSmall
                        // Pointed at: the cells' wash, as the squares (ADR 0256).
                        color: glyphHover.hovered && !Ui.keysShown ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06) : "transparent"
                    }
                    Row {
                        id: glyphRow
                        anchors.centerIn: parent
                        spacing: 4
                        Item {
                            width: 22
                            height: 22
                            Icon {
                                shade: win.shade
                                anchors.centerIn: parent
                                name: Layouts.glyph(layoutGlyph.layout)
                                size: 14
                                color: win.shaded ? Theme.subtext : Theme.muted
                            }
                        }
                        Row {
                            id: tapeDotsRow
                            visible: layoutGlyph.tapeDots.length > 0
                            y: (glyphRow.height - height) / 2
                            spacing: 3
                            Repeater {
                                model: layoutGlyph.tapeDots
                                Rectangle {
                                    required property bool modelData
                                    width: 4
                                    height: 4
                                    radius: width / 2
                                    color: win.shaded ? Theme.subtext : Theme.muted
                                    opacity: modelData ? 1 : 0.4
                                }
                            }
                        }
                        Text {
                            style: win.textStyle
                            styleColor: win.shade
                            id: stackCountText
                            visible: layoutGlyph.stackCount !== ""
                            height: 22
                            verticalAlignment: Text.AlignVCenter
                            text: layoutGlyph.stackCount
                            font.family: Theme.font
                            font.features: { "tnum": 1 }
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: win.shaded ? Theme.subtext : Theme.muted
                        }
                    }
                    HoverHandler { id: glyphHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor; onPointChanged: if (hovered) Ui.pointerMoved(glyphHover.point.scenePosition) }
                    MouseArea { anchors.fill: parent; onClicked: { Ui.close(); Layouts.openFromBar(layoutGlyph.wsId); } }
                }
            }
        }
    }

    // Project, branch and changed files: one cell, the switcher. On a side
    // only its mark and the count of changed files.
    Component {
        id: projectKind
        BarCell {
            id: projectCell
            letter: "O"
            visible: win.full
            label: "Project: " + (Projects.current ? Projects.current.name : "none")
                + (Projects.branch !== "" ? ", branch " + Projects.branch : "")
                + (Projects.changes > 0 ? ", " + Projects.changes + " changed files" : "") + ". Switch project"
            tip: label
            lit: Ui.switcher
            screenName: win.screenName
            onClicked: Ui.toggleSwitcher()
            Rectangle {
                width: 8; height: 8
                radius: Theme.radiusSmall
                color: Theme.accent
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: !win.vertical
                text: Projects.current ? Projects.current.name : "~"
                strong: true
                font.pixelSize: 13
                color: Theme.text
            }
            Icon {
                shade: win.shade
                visible: Projects.branch !== "" && !win.vertical
                name: "git-branch"; size: 14; color: win.shaded ? Theme.subtext : Theme.muted
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: Projects.branch !== "" && !win.vertical
                text: Projects.branch
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                color: win.shaded ? Theme.text : Theme.subtext
                width: Math.min(implicitWidth, 160)
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: Projects.changes > 0
                text: "+" + Projects.changes
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                strong: true
                color: Theme.turquoise
            }
        }
    }

    // The window in use (ADR 0190): its app's icon and its title (the
    // title only along the top or the bottom).
    Component {
        id: windowKind
        BarCell {
            id: active
            readonly property var toplevel: ToplevelManager.activeToplevel
            readonly property var entry: toplevel ? DesktopEntries.heuristicLookup(toplevel.appId) : null
            visible: win.full && toplevel !== null && toplevel.title !== ""
            label: toplevel ? (entry ? entry.name + ": " : "") + toplevel.title : ""
            tip: label
            spacing: 8
            IconImage {
                implicitSize: 16
                source: Quickshell.iconPath(active.entry && active.entry.icon ? active.entry.icon : (active.toplevel ? active.toplevel.appId : ""), "application-x-executable")
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: !win.vertical
                text: active.toplevel ? active.toplevel.title : ""
                font.pixelSize: 12
                color: active.ink
                width: Math.min(implicitWidth, 300)
            }
        }
    }

    // Focus timer: a bar that empties, and the time left.
    Component {
        id: focusKind
        BarCell {
            letter: "T"
            visible: Focus.running
            label: "Focus timer, " + Focus.label
            onClicked: Focus.toggle()
            Item {
                width: win.vertical ? 4 : 36
                height: win.vertical ? 24 : 4
                Rectangle { anchors.fill: parent; color: Theme.border }
                Rectangle {
                    width: win.vertical ? parent.width : parent.width * Focus.progress
                    height: win.vertical ? parent.height * Focus.progress : parent.height
                    y: win.vertical ? parent.height - height : 0
                    color: Theme.accent
                }
            }
            Label { visible: !win.vertical; text: Focus.label; font.family: Theme.font; font.features: { "tnum": 1 }; font.pixelSize: 12; color: Theme.text; style: win.textStyle; styleColor: win.shade }
        }
    }

    // The time, and beside it the date: the calendar. On a side the hours
    // over the minutes. A middle click moves to the next format (ADR 0353):
    // the date or not, 24 or 12 hours. The time keeps the room of its
    // widest form with tabular digits, so nothing beside it moves from one
    // minute to the next; the cell's middle is the bar's (BarOrder.layout).
    Component {
        id: clockKind
        BarCell {
            id: clock
            letter: "C"
            page: "calendar"
            screenName: win.screenName
            label: "Calendar, " + Clock.time
            tip: label + " · middle click: another format"
            spacing: 8
            readonly property bool persian: Layers.bar.date === "jalali"
            onMiddleClicked: Clock.cycle()
            Label {
                style: win.textStyle
                styleColor: win.shade
                id: timeText
                text: win.vertical ? Clock.time.replace(":", "\n").replace(" ", "\n") : Clock.time
                horizontalAlignment: Text.AlignHCenter
                width: win.vertical ? implicitWidth : Math.max(implicitWidth, Math.ceil(Math.max(wideA.advanceWidth, wideB.advanceWidth)))
                lineHeight: win.vertical ? 0.95 : 1
                strong: true
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 13
                color: clock.lit ? Theme.accent : Theme.text
                TextMetrics { id: wideA; font: timeText.font; text: Clock.widest[0] }
                TextMetrics { id: wideB; font: timeText.font; text: Clock.widest[Clock.widest.length - 1] }
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                // The calendar is the bar section's "date": "gregorian"
                // (the default) or "jalali" (the machine layer's in
                // Asia/Tehran, ADR 0138); whether it shows is Clock's
                // choice.
                visible: Clock.choice.date && !win.vertical
                text: clock.persian ? Clock.dateFa : Clock.dateEn
                font.family: clock.persian ? Theme.fontFa : Theme.font
                font.pixelSize: 12
                color: win.shaded ? Theme.subtext : Theme.muted
                LayoutMirroring.enabled: clock.persian
            }
        }
    }

    // What is playing (ADR 0190): play or pause, and the title.
    Component {
        id: mediaKind
        BarCell {
            id: mediaCell
            letter: "M"
            page: "media"
            visible: Media.player !== null && (win.full || Media.playing === true)
            screenName: win.screenName
            label: "Media: " + Media.title + (Media.artist !== "" ? ", " + Media.artist : "") + (Media.playing ? ", playing" : ", paused")
            tip: Media.title + (Media.artist !== "" ? " · " + Media.artist : "") + " · middle click: play or pause"
            // A middle click plays or pauses without the panel.
            onMiddleClicked: Media.toggle()
            Icon { name: Media.playing ? "pause" : "play"; size: Theme.barIcon; color: mediaCell.ink; shade: win.shade }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: !win.vertical
                text: Media.title
                font.pixelSize: 12
                color: mediaCell.ink
                width: Math.min(implicitWidth, 200)
            }
        }
    }

    // Notifications (ADR 0194): the bell and how many are unread, only
    // while some are (or unfolded); it opens the centre.
    Component {
        id: notificationsKind
        BarCell {
            id: notifCell
            letter: "I"
            page: "notifications"
            visible: Notifications.unread > 0 || win.full
            screenName: win.screenName
            label: "Notifications" + (Notifications.unread > 0 ? ", " + Notifications.unread + " unread" : "")
            tip: Notifications.unread > 0 ? Notifications.unread + " unread · SUPER+CTRL+I" : "Notifications · SUPER+CTRL+I"
            Icon { name: Notifications.unread > 0 ? "bell-ring" : "bell"; size: Theme.barIcon; color: Notifications.unread > 0 && !notifCell.lit ? Theme.accent : notifCell.ink; shade: win.shade }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: Notifications.unread > 0
                text: Notify.countLabel(Notifications.unread)
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                color: notifCell.lit ? notifCell.ink : Theme.accent
            }
        }
    }

    // The Shelf's mark (ADR 0341): pointed at, the shelf opens over it
    // with the switches and the capture tools; a click opens or closes it.
    Component {
        id: shelfKind
        BarCell {
            id: shelfCell
            letter: "H"
            stays: true
            lit: win.shelfHere
            label: "Shelf: switches and capture"
            tip: ""
            onClicked: {
                if (win.shelfHere) {
                    // Closed by hand: the pointer still on the mark does
                    // not open it again until it has left.
                    win.shelfHeld = true;
                    Ui.closeShelf();
                } else {
                    Ui.openShelf(win.screenName, false);
                }
            }
            // Bar mode (SUPER+X, then H): open with the keyboard.
            function keyActivate() {
                if (win.shelfHere) Ui.closeShelf();
                else Ui.openShelf(win.screenName, true);
            }
            Icon { name: "sliders"; size: Theme.barIcon; color: shelfCell.ink; shade: win.shade }
        }
    }

    // The switches (ADR 0190): in the bar only while on (or in bar mode);
    // off, they wait in the Shelf. Their letters work in bar mode (SUPER+X).
    Component {
        id: dndKind
        BarCell {
            id: dndCell
            letter: "Z"
            stays: true
            lit: Status.dnd === true
            visible: Status.dnd === true || (win.full && Status.dnd !== null)
            label: "Do not disturb" + (Status.dnd ? ", on" : ", off")
            tip: Status.dnd ? "Do not disturb is on: notifications wait" : "Do not disturb"
            onClicked: Status.setDnd(!Status.dnd)
            Icon { name: Status.dnd ? "bell-off" : "bell"; size: Theme.barIcon; color: dndCell.ink; shade: win.shade }
        }
    }
    Component {
        id: nightKind
        BarCell {
            id: nightCell
            letter: "L"
            stays: true
            lit: Status.nightLight
            visible: win.full || Status.nightLight
            label: "Night light" + (Status.nightLight ? ", on" : ", off")
            tip: Status.nightLight ? "Night light is on: warm, 4500 K" : "Night light"
            onClicked: Status.setNightLight(!Status.nightLight)
            Icon { name: "moon"; size: Theme.barIcon; color: nightCell.ink; shade: win.shade }
        }
    }
    Component {
        id: awakeKind
        BarCell {
            id: awakeCell
            letter: "E"
            stays: true
            lit: Toggles.keepAwake
            visible: win.full || Toggles.keepAwake
            label: "Keep awake" + (Toggles.keepAwake ? ", on" : ", off")
            tip: Toggles.keepAwake ? "Kept awake: no dim, no lock, no sleep" : "Keep the screen awake"
            onClicked: Toggles.toggleKeepAwake()
            Icon { name: "coffee"; size: Theme.barIcon; color: awakeCell.ink; shade: win.shade }
        }
    }
    Component {
        id: micKind
        BarCell {
            id: micCell
            letter: "V"
            stays: true
            visible: Toggles.hasMic && (win.full || Toggles.micMuted || Toggles.micInUse)
            alert: Toggles.micMuted
            lit: Toggles.micInUse && !Toggles.micMuted
            label: "Microphone" + (Toggles.micMuted ? ", muted" : (Toggles.micInUse ? ", an app is listening" : ""))
            tip: Toggles.micMuted ? "Microphone muted" : (Toggles.micInUse ? "An app is listening to the microphone" : "Microphone")
            onClicked: Toggles.toggleMic()
            Icon { name: Toggles.micMuted ? "mic-off" : "mic"; size: Theme.barIcon; color: micCell.ink; shade: win.shade }
        }
    }

    // Tools: a screenshot of an area, a recording of one.
    Component {
        id: shotKind
        BarCell {
            id: shotCell
            letter: "S"
            visible: win.full
            label: "Screenshot of an area"
            tip: "Screenshot: pick an area; saved and copied"
            onClicked: Toggles.screenshot(false)
            Icon { name: "camera"; size: Theme.barIcon; color: shotCell.ink; shade: win.shade }
        }
    }
    Component {
        id: recordKind
        BarCell {
            id: recCell
            letter: "R"
            visible: (win.full && Toggles.canRecord) || Toggles.recording
            alert: Toggles.recording
            label: Toggles.recording ? "Recording, " + Toggles.recordTime + ". Stop" : "Record an area of the screen"
            tip: Toggles.recording ? "Recording: click to stop and keep it in Videos" : "Record an area of the screen"
            onClicked: Toggles.toggleRecord()
            Rectangle {
                id: recDot
                visible: Toggles.recording
                width: 8; height: 8
                color: Theme.danger
                // Breathing on the render thread (ADR 0256).
                SequentialAnimation {
                    running: Toggles.recording && !Theme.reducedMotion
                    loops: Animation.Infinite
                    OpacityAnimator { target: recDot; to: 0.3; duration: 600 }
                    OpacityAnimator { target: recDot; to: 1; duration: 600 }
                }
            }
            Icon { visible: !Toggles.recording; name: "video"; size: Theme.barIcon; color: recCell.ink; shade: win.shade }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: Toggles.recording && !win.vertical
                text: Toggles.recordTime
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                color: Theme.danger
            }
        }
    }

    // The system tray: apps that live in the background. Loaded a moment
    // after the bar, like Bluetooth (it asks D-Bus). Sized by the cell's
    // own `shown`, never its `visible`, which reads false inside a hidden
    // Loader and kept it hidden forever (ADR 0263).
    Component {
        id: trayKind
        Loader {
            visible: item !== null && item.shown
            active: bluetoothLater.done
            asynchronous: true
            source: "Tray.qml"
            onLoaded: item.barWindow = win
        }
    }

    // The layout typing now (ADR 0190), when there are two or more: a
    // click types with the next, a right click opens Keyboard.
    Component {
        id: keyboardKind
        BarCell {
            id: kb
            letter: "K"
            visible: Keyboard.layouts.length > 1
            page: "keyboard"
            clickOpens: false
            screenName: win.screenName
            label: "Keyboard: " + (Keyboard.current ? Keyboard.titleOf(Keyboard.current) : "") + ". Click for the next layout, right click for Keyboard"
            tip: (Keyboard.current ? Keyboard.titleOf(Keyboard.current) : "Keyboard") + " · click: next · right click: panel"
            onClicked: Keyboard.next()
            Text {
                style: win.textStyle
                styleColor: win.shade
                text: Keyboard.currentShort
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                font.weight: Font.Bold
                color: kb.ink
            }
        }
    }

    // Display (ADR 0192): always there; its panel holds brightness, night
    // light and the monitors. Scroll over it for brightness.
    Component {
        id: displayKind
        BarCell {
            id: light
            letter: "D"
            page: "display"
            screenName: win.screenName
            label: "Display" + (Status.brightness !== null ? ", brightness " + (Status.brightness || 0) + " percent" : "")
            tip: Status.brightness !== null ? "Display: brightness " + Math.round(Status.brightness || 0) + "%, scroll to change" : "Display"
            Icon { name: "monitor"; size: Theme.barIcon; color: light.ink; shade: win.shade }
            WheelHandler {
                enabled: Status.brightness !== null
                onWheel: event => Status.setBrightness(Math.max(1, Math.min(100, (Status.brightness || 0) + (event.angleDelta.y > 0 ? 5 : -5))))
            }
        }
    }

    // Sound: the icon and the level.
    Component {
        id: soundKind
        BarCell {
            id: soundCell
            letter: "A"
            visible: win.sink !== null && win.sink.audio !== null
            readonly property bool muted: win.sink && win.sink.audio && (win.sink.audio.muted || win.sink.audio.volume === 0)
            page: "sound"
            screenName: win.screenName
            label: "Sound, " + (muted ? "muted" : Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100) + " percent")
            SoundIcon { volume: win.sink && win.sink.audio ? win.sink.audio.volume : 0; muted: soundCell.muted; size: Theme.barIcon; fit: true; color: soundCell.ink; shade: win.shade }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: win.full && !soundCell.muted
                text: Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100)
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                color: soundCell.ink
            }
        }
    }

    // Bluetooth: Quickshell's Bluetooth is asked a moment after the bar is
    // up, never while the shell loads (a missing BlueZ must not hold the
    // first frame, as with power profiles: ADR 0036). Sized by the cell's
    // `shown` (ADR 0263), like the tray.
    Timer { id: bluetoothLater; property bool done: false; interval: 1500; running: true; onTriggered: done = true }
    Component {
        id: bluetoothKind
        Loader {
            visible: item !== null && item.shown
            active: bluetoothLater.done
            asynchronous: true
            source: "BluetoothCell.qml"
            onLoaded: {
                item.screenName = Qt.binding(() => win.screenName);
                item.shade = Qt.binding(() => win.shade);
            }
        }
    }

    // Wi-Fi: the icon and the network's name.
    Component {
        id: wifiKind
        BarCell {
            id: wifiCell
            letter: "W"
            visible: Status.wifi !== null
            readonly property bool off: Status.wifi !== null && (!Status.wifi.enabled || !Status.wifi.ssid)
            page: "wifi"
            screenName: win.screenName
            label: "Wi-Fi, " + (off || !Status.wifi ? "not connected" : Status.wifi.ssid)
            WifiIcon {
                shade: win.shade
                size: Theme.barIcon
                fit: true
                off: wifiCell.off
                level: Status.wifiLevel
                color: wifiCell.ink
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                visible: win.full && !wifiCell.off && !win.vertical
                text: Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : ""
                font.pixelSize: 12
                color: wifiCell.ink
                width: Math.min(implicitWidth, 120)
            }
        }
    }

    // Battery: the charge to scale, red when low, a bolt on the charger,
    // green while charging (ADR 0270).
    Component {
        id: batteryKind
        BarCell {
            id: batteryCell
            letter: "P"
            visible: Status.battery !== null
            readonly property bool charging: Status.battery !== null && Status.battery.state === "charging"
            page: "battery"
            screenName: win.screenName
            alert: Status.battery !== null && Status.battery.low && !charging
            label: "Battery, " + (Status.battery ? Status.battery.percent : 0) + " percent" + (charging ? ", charging" : "")
            BatteryIcon {
                shade: win.shade
                size: Theme.barIcon
                fit: true
                percent: Status.battery ? Status.battery.percent : 0
                charging: batteryCell.charging
                plugged: Status.plugged
                color: batteryCell.ink
                boltColor: batteryCell.alert ? Theme.danger : Theme.success
            }
            Label {
                style: win.textStyle
                styleColor: win.shade
                // At rest only when low or charging; always when unfolded.
                visible: win.full || batteryCell.alert || batteryCell.charging
                text: Status.battery ? Status.battery.percent : ""
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 12
                color: batteryCell.ink
            }
        }
    }

    // Updates (ADR 0218): only while updates wait, found by the check the
    // shell runs on its own. Power is in the menu (SUPER+Space, System)
    // and on SUPER+CTRL+Esc, not on the bar.
    Component {
        id: updatesKind
        BarCell {
            id: cellU
            visible: Updates.packages.length > 0
            letter: "U"
            page: "updates"
            screenName: win.screenName
            label: Updates.packages.length === 1 ? "1 update" : Updates.packages.length + " updates"
            Icon { name: "download"; size: Theme.barIcon; color: cellU.lit ? cellU.ink : Theme.accent; shade: win.shade }
        }
    }
}
