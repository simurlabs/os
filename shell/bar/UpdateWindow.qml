import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components
import "../services/UpdateLogic.js" as Fmt

// The update's own window (ADR 0338, larger and clearer in ADR 0369), in
// the middle of the screen in use, opened by Update now. Its name alone at
// the top; then three numbers (download speed, the size left of the
// whole, packages done of all) and one accent bar under them for the
// whole update: the window's one light. Below, one row per package: its
// name, its version change muted after it, and on the right its bytes with
// a thin neutral bar while it downloads, a tick once done, its size alone
// while it waits; while installing, Installed, Installing or Waiting. The
// package moving most is the lit row. A lost connection replaces the
// numbers with one mark and two lines, and offers Update again. At the end
// Up to date, or Restart now and Later when the new system needs a
// restart. Escape closes it (an update going on keeps going, and the
// Updates panel still shows it); Enter presses the default button.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property bool shown: Updates.windowOpen && onThisScreen
    readonly property var size: Fmt.windowSize(modelData ? modelData.width : 800, modelData ? modelData.height : 800)

    WlrLayershell.namespace: "simurvan-update"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: shown ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"
    visible: shown

    onShownChanged: if (shown)
        Qt.callLater(() => win.first().forceActiveFocus())
    // Its buttons change with the phase (Update, Hide, Restart now): the
    // focus moves to the one that is there (review on #397).
    onPhaseChanged: if (shown)
        Qt.callLater(() => win.first().forceActiveFocus())
    onViewChanged: if (shown)
        Qt.callLater(() => win.first().forceActiveFocus())
    // The default button: what Enter presses.
    function first() {
        if (restartNow.visible)
            return restartNow;
        if (againButton.visible)
            return againButton;
        if (startButton.visible)
            return startButton;
        return closeButton;
    }

    readonly property var also: Updates.also.map(a => ({
                name: a.name,
                size: a.size,
                along: true
            }))
    readonly property int count: Updates.packages.length + Updates.also.length
    readonly property string phase: Updates.updating ? "running" : Updates.finished ? (Updates.runReboot !== "" || (Updates.restart && Updates.rebootWhy === "desktop") ? "restart" : "done") : "ready"
    // What the window shows: ready, downloading, installing, offline,
    // elsewhere (an update started outside it runs) or done.
    readonly property string view: Fmt.windowState({
        updating: Updates.updating,
        finished: Updates.finished,
        step: Updates.step,
        error: Updates.error,
        elsewhere: Updates.elsewhere
    })
    readonly property var rows: Updates.queue.length > 0 || win.phase !== "ready" ? Fmt.runList(Updates.queue, Updates.packages) : Updates.packages.concat(win.also)
    // The whole download: the queue's sizes once known, else the check's.
    readonly property real total: Updates.queue.length > 0 ? Updates.queue.reduce((a, x) => a + (Number(x.size) || 0), 0) : Updates.download
    readonly property int installedCount: Object.keys(Updates.installed).length
    // The package installing now: the first not done, while pacman installs.
    readonly property string current: {
        if (win.view !== "installing" || Updates.step !== "install" || Updates.phase !== "install")
            return "";
        for (const r of win.rows)
            if (Updates.installed[r.name] !== true && !r.dropped)
                return r.name;
        return "";
    }
    // The three numbers (or fewer), big, each with its word under it.
    readonly property var numbers: {
        switch (win.view) {
        case "downloading":
            if (Updates.step !== "download")
                return [
                    {
                        big: Fmt.stepTitle(Updates.step),
                        small: win.total > 0 ? Fmt.leftOf(win.total) : ""
                    }
                ];
            return [
                {
                    big: Fmt.speedText(Updates.speed),
                    small: "Download speed"
                },
                {
                    big: Fmt.bytesFine(Math.max(0, Updates.stepTotal - Updates.stepDone)),
                    small: Fmt.leftOf(Updates.stepTotal)
                },
                {
                    big: Fmt.countOf(Fmt.downloadedCount(Updates.queue, Updates.got), Updates.queue.length),
                    small: "Packages downloaded"
                }
            ];
        case "installing":
            return [
                {
                    big: Updates.step === "install" ? Fmt.installTitle(Updates.phase) : Fmt.stepTitle(Updates.step),
                    small: win.total > 0 ? "Downloaded " + Fmt.bytesFine(win.total) : ""
                },
                {
                    big: Fmt.countOf(win.installedCount, Updates.stepTotal > 0 && Updates.step === "install" ? Updates.stepTotal : win.rows.length),
                    small: "Packages installed"
                }
            ];
        case "done":
            return [
                {
                    big: "Up to date",
                    small: Fmt.doneLine(win.rows.length, win.total)
                }
            ];
        case "elsewhere":
            return [
                {
                    big: "Updating elsewhere",
                    small: "Another update is running (process " + Updates.elsewherePid + "); it goes on if you close this."
                }
            ];
        case "ready":
            return win.count === 0 ? [
                {
                    big: Updates.checked ? "Up to date" : "Checking for updates",
                    small: ""
                }
            ] : [
                {
                    big: String(win.count),
                    small: win.count === 1 ? "Package" : "Packages"
                },
                {
                    big: Fmt.bytesFine(win.total),
                    small: "To download"
                }
            ].filter(n => n.small !== "To download" || win.total > 0);
        default:
            return [];
        }
    }
    // How far the whole update is, for the one light; -1 while it moves
    // with no count (the lists, the snapshot, the check).
    readonly property real far: {
        if (win.view === "done")
            return 1;
        if (win.view === "downloading")
            return Updates.step === "download" && Updates.stepTotal > 0 ? Fmt.fraction(Updates.stepDone, Updates.stepTotal) : -1;
        if (win.view === "installing")
            return Updates.step === "install" && Updates.stepTotal > 0 ? Fmt.fraction(win.installedCount, Updates.stepTotal) : -1;
        return 0;
    }

    // The desktop, dimmed: one thing to look at.
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, Theme.dark ? 0.45 : 0.25)
        MouseArea {
            anchors.fill: parent
            onClicked: Updates.closeWindow()
        }
    }

    Card {
        id: card
        anchors.centerIn: parent
        width: win.size.width
        height: win.size.height
        // Clicks on the card stay on it.
        MouseArea {
            anchors.fill: parent
        }
        // Unframed: the theme's own 1 px border, never the accent's frame.
        frame: false

        FocusScope {
            anchors.fill: parent
            anchors.margins: 32
            focus: true
            Keys.onEscapePressed: Updates.closeWindow()
            Keys.onReturnPressed: win.first().clicked(false)
            Keys.onEnterPressed: win.first().clicked(false)

            ColumnLayout {
                anchors.fill: parent
                spacing: 0

                // The window's name, alone.
                Label {
                    text: "System update"
                    strong: true
                    font.pixelSize: Math.round(16 * Appearance.textScale)
                }

                // The numbers.
                RowLayout {
                    id: numbersRow
                    Layout.fillWidth: true
                    Layout.topMargin: 18
                    visible: win.view !== "offline"
                    spacing: 0
                    Repeater {
                        model: win.numbers
                        ColumnLayout {
                            required property var modelData
                            required property int index
                            Layout.preferredWidth: win.numbers.length === 1 ? numbersRow.width : numbersRow.width / 3
                            Layout.fillWidth: index === win.numbers.length - 1
                            spacing: 2
                            Label {
                                Layout.fillWidth: true
                                text: modelData.big
                                strong: true
                                font.pixelSize: Math.round(26 * Appearance.textScale)
                                font.features: {
                                    "tnum": 1
                                }
                            }
                            Label {
                                Layout.fillWidth: true
                                visible: text !== ""
                                text: modelData.small
                                small: true
                                color: Theme.muted
                            }
                        }
                    }
                }

                // A lost connection: one mark and two lines.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 18
                    visible: win.view === "offline"
                    spacing: 16
                    Icon {
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 4
                        name: "wifi-off"
                        size: 26
                        color: Theme.danger
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        Label {
                            text: "Connection lost"
                            strong: true
                            font.pixelSize: Math.round(22 * Appearance.textScale)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: "Nothing was changed. Update again once you are back online."
                            color: Theme.subtext
                        }
                    }
                }

                // The one light: how far the whole update is.
                Rectangle {
                    id: bar
                    Layout.fillWidth: true
                    Layout.topMargin: 18
                    implicitHeight: 3
                    visible: win.view === "downloading" || win.view === "installing" || win.view === "done"
                    color: Theme.raised
                    clip: true
                    readonly property bool counted: win.far >= 0
                    onCountedChanged: if (counted)
                        light.x = 0
                    Accessible.role: Accessible.ProgressBar
                    Accessible.name: win.numbers.length > 0 ? win.numbers[0].big : "System update"
                    Rectangle {
                        id: light
                        height: parent.height
                        width: bar.counted ? parent.width * win.far : parent.width * 0.28
                        color: Theme.accent
                        Behavior on width {
                            NumberAnimation {
                                duration: Theme.motionSlow
                                easing.type: Theme.curve
                            }
                        }
                        XAnimator on x {
                            running: !bar.counted && win.shown && !Theme.reducedMotion
                            loops: Animation.Infinite
                            from: -light.width
                            to: bar.width
                            duration: 1400
                            easing.type: Easing.InOutSine
                        }
                    }
                }

                // One row per package.
                ListView {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.topMargin: 16
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    model: win.rows
                    // The row moving (downloading most, or installing) stays in view.
                    readonly property string lit: win.view === "downloading" ? Updates.moving : win.current
                    onLitChanged: {
                        for (let i = 0; i < win.rows.length; i++)
                            if (win.rows[i].name === lit) {
                                list.positionViewAtIndex(i, ListView.Contain);
                                return;
                            }
                    }
                    delegate: Item {
                        id: row
                        required property var modelData
                        readonly property var st: Fmt.rowState(modelData.size, Updates.got[modelData.name], Updates.installed[modelData.name] === true)
                        readonly property bool ticked: win.phase !== "ready" && Updates.installed[modelData.name] === true
                        readonly property bool done: row.ticked || (win.view === "downloading" && row.st.state === "downloaded")
                        readonly property bool waiting: win.view === "downloading" ? row.st.state === "waiting" : win.view === "installing" && !row.ticked && row.modelData.name !== win.current
                        width: list.width
                        height: 40
                        // The lit row: the package moving most.
                        Rectangle {
                            anchors.fill: parent
                            visible: row.modelData.name === list.lit && list.lit !== ""
                            color: Theme.raised
                        }
                        Icon {
                            id: tick
                            x: 12
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.done
                            name: "check"
                            size: 14
                            color: Theme.success
                        }
                        Label {
                            id: rowName
                            x: 40
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(implicitWidth, row.width * 0.36)
                            text: row.modelData.name
                            color: row.waiting ? Theme.subtext : Theme.text
                        }
                        // Its version change, muted after the name; a long
                        // one loses its middle, never wraps.
                        Label {
                            anchors.left: rowName.right
                            anchors.leftMargin: 10
                            anchors.right: rowEnd.left
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            text: Fmt.versions(row.modelData)
                            small: true
                            color: Theme.muted
                            elide: Text.ElideMiddle
                            wrapMode: Text.NoWrap
                            maximumLineCount: 1
                            font.features: {
                                "tnum": 1
                            }
                        }
                        Row {
                            id: rowEnd
                            anchors.right: parent.right
                            anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 36
                            // Its own download: a thin neutral bar.
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                visible: win.view === "downloading" && row.st.state === "downloading"
                                width: 96
                                height: 3
                                color: Theme.border
                                Rectangle {
                                    height: parent.height
                                    width: parent.width * row.st.fraction
                                    color: Theme.subtext // the row's bar, never the accent
                                }
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                // A fixed width, so the bars line up.
                                width: Math.max(implicitWidth, 112)
                                horizontalAlignment: Text.AlignRight
                                text: win.view === "installing" ? Fmt.installRow(row.modelData.name, Updates.installed, win.current) : win.view === "done" ? (row.modelData.dropped ? "Removed" : "Installed") : row.modelData.dropped ? "leaves" : Fmt.rowRight(win.view === "downloading" ? row.st.state : "waiting", Updates.got[row.modelData.name], row.modelData.size)
                                small: true
                                color: Theme.muted
                                font.features: {
                                    "tnum": 1
                                }
                            }
                        }
                    }
                }

                // What to do now.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 16
                    spacing: 8
                    Label {
                        Layout.fillWidth: true
                        text: win.phase === "restart" ? Fmt.rebootLine(Updates.rebootWhy) : win.view === "ready" && Updates.error !== "" ? Updates.error : ""
                        small: true
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        color: win.phase === "restart" ? Theme.muted : Theme.danger
                    }
                    Button {
                        id: laterButton
                        visible: win.phase === "restart"
                        text: "Later"
                        onClicked: {
                            Updates.later();
                            Updates.closeWindow();
                        }
                    }
                    Button {
                        id: restartNow
                        visible: win.phase === "restart"
                        text: "Restart now"
                        primary: true
                        onClicked: Updates.restartNow()
                    }
                    Button {
                        id: notNow
                        visible: win.view === "ready" && win.count > 0
                        text: "Not now"
                        onClicked: Updates.closeWindow()
                    }
                    Button {
                        id: closeButton
                        visible: win.phase !== "restart" && !notNow.visible
                        text: win.phase === "running" ? "Hide" : "Close"
                        primary: win.view === "done" || win.view === "elsewhere" || (win.view === "ready" && win.count === 0)
                        onClicked: Updates.closeWindow()
                    }
                    Button {
                        id: againButton
                        visible: win.view === "offline"
                        text: "Update again"
                        primary: true
                        onClicked: Updates.update()
                    }
                    Button {
                        id: startButton
                        visible: win.view === "ready" && win.count > 0
                        text: "Update"
                        primary: true
                        onClicked: Updates.update()
                    }
                }
            }
        }
    }
}
