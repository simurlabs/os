import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import Quickshell.Widgets
import qs.services
import qs.components
import "../services/Notify.js" as Notify

// The bar (ADR 0187): one square strip along the bottom edge. Left, what
// you work in (the launcher, workspaces, project and branch); middle, the
// time; right, the machine, each part its own cell that opens its own
// panel right above it (Wi-Fi opens Wi-Fi, never a list of everything).
// Every panel also has its key (services/Shortcuts.qml). Nothing here ever
// opens a file or a terminal: settings live in panels.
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

    readonly property int barHeight: Layers.bar.height || 34

    anchors.bottom: !Ui.barOnTop
    anchors.top: Ui.barOnTop
    anchors.left: true
    anchors.right: true
    implicitHeight: barHeight
    exclusiveZone: barHeight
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

    readonly property var sink: Pipewire.defaultAudioSink
    PwObjectTracker { objects: [win.sink] }
    readonly property string screenName: modelData ? modelData.name : ""

    // ---------------------------------------------------- bar mode
    // Every cell that answers to a letter, left to right as drawn.
    function cells() {
        const out = [];
        const take = c => { if (c && c.letter !== undefined && c.letter !== "" && c.visible) out.push(c); };
        for (const c of left.children) take(c);
        take(clock);
        for (const c of right.children) take(c.item !== undefined ? c.item : c);
        return out;
    }
    property int selected: -1
    onSelectedChanged: { const all = cells(); for (let i = 0; i < all.length; i++) all[i].selected = i === selected; }
    onKeyedChanged: { selected = -1; if (keyed) keys.forceActiveFocus(); }
    function run(c) {
        if (!c) return;
        c.activate();
        if (!c.stays || c.page !== "") Ui.barMode = false;
    }
    Item {
        id: keys
        focus: win.keyed
        Keys.onPressed: event => {
            const all = win.cells();
            const k = event.key;
            if (k === Qt.Key_Escape || (k === Qt.Key_X && (event.modifiers & Qt.MetaModifier))) {
                Ui.barMode = false;
            } else if (k === Qt.Key_Left || k === Qt.Key_Right || k === Qt.Key_Tab || k === Qt.Key_Backtab) {
                const step = (k === Qt.Key_Left || k === Qt.Key_Backtab) ? -1 : 1;
                win.selected = (win.selected < 0 ? (step > 0 ? -1 : all.length) : win.selected) + step;
                win.selected = (win.selected + all.length) % all.length;
            } else if ((k === Qt.Key_Up || k === Qt.Key_Down) && (event.modifiers & Qt.ShiftModifier)) {
                Ui.setBarEdge(k === Qt.Key_Up ? "top" : "bottom");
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

    // The ghost of the bar where a drag would put it (ADR 0191): over
    // everything, taking no input.
    PanelWindow {
        screen: win.modelData
        visible: drag.dragging
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        anchors { top: true; bottom: true; left: true; right: true }
        WlrLayershell.namespace: "simurvan-bar-ghost"
        WlrLayershell.layer: WlrLayer.Overlay
        mask: Region {}
        Rectangle {
            width: parent.width
            height: win.barHeight
            y: drag.target === "top" ? 0 : parent.height - height
            color: Qt.rgba(Theme.accent.r, Theme.accent.g, Theme.accent.b, 0.18)
            border.color: Theme.accent
            border.width: 2
            Behavior on y { YAnimator { duration: Theme.motion; easing.type: Theme.curve } }
        }
        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            y: drag.target === "top" ? win.barHeight + 16 : parent.height - win.barHeight - 16 - height
            width: ghostText.implicitWidth + 28
            height: 34
            color: Theme.surface
            border.color: Theme.accent
            border.width: Theme.borderWidth
            Label {
                id: ghostText
                anchors.centerIn: parent
                text: drag.target === Ui.barEdge ? "Drag up or down to move the bar" : "Let go: the bar moves to the " + drag.target
                color: Theme.text
            }
        }
    }

    // What the keys do, above the clock while bar mode is on.
    PopupWindow {
        anchor.item: clock
        anchor.edges: Ui.barOnTop ? Edges.Bottom : Edges.Top
        anchor.gravity: Ui.barOnTop ? Edges.Bottom : Edges.Top
        anchor.margins.top: Ui.barOnTop ? 8 : -8
        visible: win.keyed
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
                    model: [["A–Z", "The cell's letter"], ["←→", "Move"], ["Enter", "Run"], ["1–9", "Workspace"], ["Space", "Menu"], ["Shift+↑↓", "Move the bar"], ["Esc", "Leave"]]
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

    Rectangle {
        id: bar
        anchors.fill: parent
        color: Theme.surface
        // Drag the bar by any empty part of it to the top or the bottom of
        // the screen (ADR 0191). A ghost shows where it lands; letting go
        // moves it there and it stays there.
        MouseArea {
            id: drag
            anchors.fill: parent
            preventStealing: true
            cursorShape: dragging ? Qt.ClosedHandCursor : Qt.ArrowCursor
            property bool dragging: false
            property real startY: 0
            property string target: Ui.barEdge
            onPressed: m => { startY = m.y; dragging = false; target = Ui.barEdge; }
            onPositionChanged: m => {
                if (!pressed) return;
                if (!dragging && Math.abs(m.y - startY) > 10) dragging = true;
                if (!dragging) return;
                const h = win.screen ? win.screen.height : 1080;
                const base = Ui.barOnTop ? 0 : h - win.barHeight;
                target = (base + m.y) < h / 2 ? "top" : "bottom";
            }
            // A click on the bar's empty part closes the open panel (its
            // window lets the bar's clicks through, ADR 0256).
            onReleased: {
                if (dragging) Ui.setBarEdge(target);
                else if (Ui.page !== "") Ui.close();
                dragging = false;
            }
            onCanceled: dragging = false
        }

        // The hairline on the desktop's side: the bar's one edge.
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            y: Ui.barOnTop ? parent.height - height : 0
            height: Theme.borderWidth
            color: Theme.border
        }

        // ---------------------------------------------------------- left
        Row {
            id: left
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom

            // The launcher: the Simurgh in the theme's accent (ADR 0239),
            // answering like every cell (ADR 0256): a plain fill when
            // pointed at, tinted with the accent while the menu is open on
            // this screen, with the line on its edge.
            Item {
                width: parent.height
                height: parent.height
                Accessible.role: Accessible.Button
                Accessible.name: "Launcher"
                Accessible.onPressAction: Ui.launcher()
                CellFace {
                    hovered: launchHover.hovered
                    pressed: launchMouse.pressed
                    open: Ui.launcherOpen && win.here
                    threaded: true
                    press: launchMark
                }
                HoverHandler { id: launchHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor }
                SimurghMark { id: launchMark; anchors.centerIn: parent; size: Math.round(parent.height * 0.65); color: Theme.accent }
                MouseArea { id: launchMouse; anchors.fill: parent; onClicked: Ui.launcher() }
            }

            // Workspaces: numbered squares, 1..5 at least (more when used).
            Item {
                width: dots.implicitWidth + 16
                height: parent.height
                Row {
                    id: dots
                    anchors.centerIn: parent
                    spacing: 4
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
                            required property int modelData
                            readonly property var ws: Hyprland.workspaces.values.find(w => w.id === modelData)
                            readonly property bool active: !!(Hyprland.focusedWorkspace && Hyprland.focusedWorkspace.id === modelData)
                            readonly property bool used: !!(ws && ws.toplevels.values.length > 0)
                            // The apps on it, up to three icons, beside its number.
                            readonly property var apps: {
                                if (!ws || !win.full) return [];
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
                            color: active ? Theme.accent : (wsHover.hovered ? Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.07 : 0.06) : "transparent")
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
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: parent.parent.modelData
                                    font.family: Theme.font
                                    font.features: { "tnum": 1 }
                                    font.pixelSize: 11
                                    font.weight: parent.parent.active ? Font.Bold : Font.Medium
                                    color: parent.parent.active ? Theme.accentInk : (parent.parent.used ? Theme.text : Theme.muted)
                                }
                                Repeater {
                                    model: parent.parent.apps
                                    IconImage {
                                        required property string modelData
                                        anchors.verticalCenter: parent.verticalCenter
                                        implicitSize: 14
                                        readonly property var entry: DesktopEntries.heuristicLookup(modelData)
                                        source: Quickshell.iconPath(entry && entry.icon ? entry.icon : modelData, "application-x-executable")
                                    }
                                }
                            }
                            HoverHandler { id: wsHover; acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad; cursorShape: Qt.PointingHandCursor }
                            MouseArea { anchors.fill: parent; onClicked: { Ui.close(); Hypr.focusWorkspace(parent.modelData); } }
                        }
                    }
                }
            }
            Sep { visible: win.full }

            // Project, branch and changed files: one cell, the switcher.
            BarCell {
                id: cell2
                letter: "O"
                visible: win.full
                label: "Project: " + (Projects.current ? Projects.current.name : "none")
                    + (Projects.branch !== "" ? ", branch " + Projects.branch : "")
                    + (Projects.changes > 0 ? ", " + Projects.changes + " changed files" : "") + ". Switch project"
                lit: Ui.switcher
                screenName: win.screenName
                onClicked: Ui.toggleSwitcher()
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 8; height: 8
                    radius: Theme.radiusSmall
                    color: Theme.accent
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Projects.current ? Projects.current.name : "~"
                    strong: true
                    font.pixelSize: 13
                    color: Theme.text
                }
                Icon {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.branch !== ""
                    name: "git-branch"; size: 14; color: Theme.muted
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.branch !== ""
                    text: Projects.branch
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    color: Theme.subtext
                    width: Math.min(implicitWidth, 160)
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Projects.changes > 0
                    text: "+" + Projects.changes
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    strong: true
                    color: Theme.turquoise
                }
            }
            Sep { visible: active.visible }

            // The window in use (ADR 0190): its app's icon and its title.
            // A click opens the overview of windows when it exists; for now
            // it says the whole title.
            BarCell {
                id: active
                readonly property var toplevel: ToplevelManager.activeToplevel
                readonly property var entry: toplevel ? DesktopEntries.heuristicLookup(toplevel.appId) : null
                visible: win.full && toplevel !== null && toplevel.title !== ""
                label: toplevel ? (entry ? entry.name + ": " : "") + toplevel.title : ""
                tip: label
                spacing: 8
                IconImage {
                    anchors.verticalCenter: parent.verticalCenter
                    implicitSize: 16
                    source: Quickshell.iconPath(active.entry && active.entry.icon ? active.entry.icon : (active.toplevel ? active.toplevel.appId : ""), "application-x-executable")
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: active.toplevel ? active.toplevel.title : ""
                    font.pixelSize: 12
                    color: active.ink
                    width: Math.min(implicitWidth, 300)
                }
            }
            Sep { visible: Focus.running }

            // Focus timer: a bar that empties, and the time left.
            BarCell {
                id: cell3
                letter: "T"
                visible: Focus.running
                label: "Focus timer, " + Focus.label
                onClicked: Focus.toggle()
                Item {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 36; height: 4
                    Rectangle { anchors.fill: parent; color: Theme.border }
                    Rectangle { width: parent.width * Focus.progress; height: parent.height; color: Theme.accent }
                }
                Label { anchors.verticalCenter: parent.verticalCenter; text: Focus.label; font.family: Theme.font; font.features: { "tnum": 1 }; font.pixelSize: 12; color: Theme.text }
            }
        }

        // -------------------------------------------------------- middle
        // The time, and under it the date: the calendar.
        BarCell {
            id: clock
            letter: "C"
            // Centred on a whole pixel (ADR 0256): no half-pixel edge.
            x: Math.round((parent.width - width) / 2)
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            page: "calendar"
            screenName: win.screenName
            label: "Calendar, " + Clock.time
            readonly property bool persian: Layers.bar.date === "jalali"
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: Clock.time
                strong: true
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: 13
                color: clock.lit ? Theme.accent : Theme.text
            }
            Label {
                // The bar section: "date" is "gregorian" (the default),
                // "jalali" (the machine layer's in Asia/Tehran, ADR 0138)
                // or "none".
                anchors.verticalCenter: parent.verticalCenter
                visible: Layers.bar.date !== "none"
                text: clock.persian ? Clock.dateFa : Clock.dateEn
                font.family: clock.persian ? Theme.fontFa : Theme.font
                font.pixelSize: 12
                color: Theme.muted
                LayoutMirroring.enabled: clock.persian
            }
        }

        // --------------------------------------------------------- right
        Row {
            id: right
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: parent.bottom

            // What is playing (ADR 0190): play or pause, and the title.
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
                Icon { anchors.verticalCenter: parent.verticalCenter; name: Media.playing ? "pause" : "play"; size: 14; color: mediaCell.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Media.title
                    font.pixelSize: 12
                    color: mediaCell.ink
                    width: Math.min(implicitWidth, 200)
                }
            }
            Sep { visible: mediaCell.visible }

            // Notifications (ADR 0194): the bell and how many are unread,
            // only while some are (or unfolded); it opens the centre.
            BarCell {
                id: notifCell
                letter: "I"
                page: "notifications"
                visible: Notifications.unread > 0 || win.full
                screenName: win.screenName
                label: "Notifications" + (Notifications.unread > 0 ? ", " + Notifications.unread + " unread" : "")
                tip: Notifications.unread > 0 ? Notifications.unread + " unread · SUPER+CTRL+I" : "Notifications · SUPER+CTRL+I"
                Icon { anchors.verticalCenter: parent.verticalCenter; name: Notifications.unread > 0 ? "bell-ring" : "bell"; size: 16; color: Notifications.unread > 0 && !notifCell.lit ? Theme.accent : notifCell.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Notifications.unread > 0
                    text: Notify.countLabel(Notifications.unread)
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    color: notifCell.lit ? notifCell.ink : Theme.accent
                }
            }

            // The switches (ADR 0190), always shown: dim when off, saffron
            // when on. Their letters work in bar mode (SUPER+X).
            BarCell {
                id: dndCell
                letter: "Z"
                stays: true
                lit: Status.dnd === true
                visible: Status.dnd === true || (win.full && Status.dnd !== null)
                label: "Do not disturb" + (Status.dnd ? ", on" : ", off")
                tip: Status.dnd ? "Do not disturb is on: notifications wait" : "Do not disturb"
                onClicked: Status.setDnd(!Status.dnd)
                Icon { anchors.verticalCenter: parent.verticalCenter; name: Status.dnd ? "bell-off" : "bell"; size: 16; color: dndCell.ink }
            }
            BarCell {
                id: nightCell
                letter: "L"
                stays: true
                lit: Status.nightLight
                visible: win.full || Status.nightLight
                label: "Night light" + (Status.nightLight ? ", on" : ", off")
                tip: Status.nightLight ? "Night light is on: warm, 4500 K" : "Night light"
                onClicked: Status.setNightLight(!Status.nightLight)
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "moon"; size: 16; color: nightCell.ink }
            }
            BarCell {
                id: awakeCell
                letter: "E"
                stays: true
                lit: Toggles.keepAwake
                visible: win.full || Toggles.keepAwake
                label: "Keep awake" + (Toggles.keepAwake ? ", on" : ", off")
                tip: Toggles.keepAwake ? "Kept awake: no dim, no lock, no sleep" : "Keep the screen awake"
                onClicked: Toggles.toggleKeepAwake()
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "coffee"; size: 16; color: awakeCell.ink }
            }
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
                Icon { anchors.verticalCenter: parent.verticalCenter; name: Toggles.micMuted ? "mic-off" : "mic"; size: 16; color: micCell.ink }
            }
            Sep { visible: win.full }

            // Tools: a screenshot of an area, a recording of one.
            BarCell {
                id: shotCell
                letter: "S"
                visible: win.full
                label: "Screenshot of an area"
                tip: "Screenshot: pick an area; saved and copied"
                onClicked: Toggles.screenshot(false)
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "camera"; size: 16; color: shotCell.ink }
            }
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
                    anchors.verticalCenter: parent.verticalCenter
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
                Icon { anchors.verticalCenter: parent.verticalCenter; visible: !Toggles.recording; name: "video"; size: 16; color: recCell.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: Toggles.recording
                    text: Toggles.recordTime
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    color: Theme.danger
                }
            }
            Sep { visible: win.full }

            // The system tray: apps that live in the background. Loaded a
            // moment after the bar, like Bluetooth (it asks D-Bus). Sized by
            // the cell's own `shown`, never its `visible`, which reads false
            // inside a hidden Loader and kept it hidden forever (ADR 0263).
            Loader {
                height: parent.height
                width: item && item.shown ? item.implicitWidth : 0
                visible: width > 0
                active: bluetoothLater.done
                asynchronous: true
                source: "Tray.qml"
                onLoaded: item.barWindow = win
            }

            // The layout typing now (ADR 0190), when there are two or more:
            // a click types with the next, a right click opens Keyboard.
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
                    anchors.verticalCenter: parent.verticalCenter
                    text: Keyboard.currentShort
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    font.weight: Font.Bold
                    color: kb.ink
                }
            }

            // Display (ADR 0192): always there; its panel holds brightness,
            // night light and the monitors. Scroll over it for brightness.
            BarCell {
                id: light
                letter: "D"
                page: "display"
                screenName: win.screenName
                label: "Display" + (Status.brightness !== null ? ", brightness " + (Status.brightness || 0) + " percent" : "")
                tip: Status.brightness !== null ? "Display: brightness " + Math.round(Status.brightness || 0) + "%, scroll to change" : "Display"
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "monitor"; size: 16; color: light.ink }
                WheelHandler {
                    enabled: Status.brightness !== null
                    onWheel: event => Status.setBrightness(Math.max(1, Math.min(100, (Status.brightness || 0) + (event.angleDelta.y > 0 ? 5 : -5))))
                }
            }

            // Sound: the icon and the level.
            BarCell {
                id: cell5
                letter: "A"
                visible: win.sink !== null && win.sink.audio !== null
                readonly property bool muted: win.sink && win.sink.audio && (win.sink.audio.muted || win.sink.audio.volume === 0)
                page: "sound"
                screenName: win.screenName
                label: "Sound, " + (muted ? "muted" : Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100) + " percent")
                SoundIcon { anchors.verticalCenter: parent.verticalCenter; volume: win.sink && win.sink.audio ? win.sink.audio.volume : 0; muted: cell5.muted; size: 20; color: cell5.ink }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: win.full && !cell5.muted
                    text: Math.round((win.sink && win.sink.audio ? win.sink.audio.volume : 0) * 100)
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    color: cell5.ink
                }
            }

            // Bluetooth: Quickshell's Bluetooth is asked a moment after the
            // bar is up, never while the shell loads (a missing BlueZ must
            // not hold the first frame, as with power profiles: ADR 0036).
            // Sized by the cell's `shown` (ADR 0263), like the tray.
            Loader {
                height: parent.height
                width: item && item.shown ? item.implicitWidth : 0
                visible: width > 0
                active: bluetoothLater.done
                asynchronous: true
                source: "BluetoothCell.qml"
                onLoaded: item.screenName = Qt.binding(() => win.screenName)
                Timer { id: bluetoothLater; property bool done: false; interval: 1500; running: true; onTriggered: done = true }
            }

            // Wi-Fi: the icon and the network's name.
            BarCell {
                id: cell6
                letter: "W"
                visible: Status.wifi !== null
                readonly property bool off: Status.wifi !== null && (!Status.wifi.enabled || !Status.wifi.ssid)
                page: "wifi"
                screenName: win.screenName
                label: "Wi-Fi, " + (off || !Status.wifi ? "not connected" : Status.wifi.ssid)
                WifiIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    off: cell6.off
                    level: Status.wifiLevel
                    color: cell6.ink
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: win.full && !cell6.off
                    text: Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : ""
                    font.pixelSize: 12
                    color: cell6.ink
                    width: Math.min(implicitWidth, 120)
                }
            }

            // Battery: the charge to scale, red when low, a bolt on the
            // charger, green while charging (ADR 0270).
            BarCell {
                id: cell7
                letter: "P"
                visible: Status.battery !== null
                readonly property bool charging: Status.battery !== null && Status.battery.state === "charging"
                page: "battery"
                screenName: win.screenName
                alert: Status.battery !== null && Status.battery.low && !charging
                label: "Battery, " + (Status.battery ? Status.battery.percent : 0) + " percent" + (charging ? ", charging" : "")
                BatteryIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    percent: Status.battery ? Status.battery.percent : 0
                    charging: cell7.charging
                    plugged: Status.plugged
                    color: cell7.ink
                    boltColor: cell7.alert ? Theme.danger : Theme.success
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    // At rest only when low or charging; always when unfolded.
                    visible: win.full || cell7.alert || cell7.charging
                    text: Status.battery ? Status.battery.percent : ""
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    color: cell7.ink
                }
            }

            // Updates (ADR 0218): only while updates wait, found by the
            // check the shell runs on its own. Power is in the menu
            // (SUPER+Space, System) and on SUPER+CTRL+Esc, not on the bar.
            Sep { visible: cellU.visible }
            BarCell {
                id: cellU
                visible: Updates.packages.length > 0
                letter: "U"
                page: "updates"
                screenName: win.screenName
                label: Updates.packages.length === 1 ? "1 update" : Updates.packages.length + " updates"
                horizontalPadding: 13
                Icon { anchors.verticalCenter: parent.verticalCenter; name: "download"; size: 16; color: cellU.lit ? cellU.ink : Theme.accent }
            }
        }
    }

    // A hairline between groups of cells.
    component Sep: Rectangle {
        anchors.verticalCenter: parent ? parent.verticalCenter : undefined
        width: Theme.borderWidth
        height: 16
        color: Theme.border
    }
}
