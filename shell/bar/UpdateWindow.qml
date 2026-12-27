import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components
import "../services/UpdateLogic.js" as Fmt

// The update's own window (ADR 0338), a square in the middle of the screen
// in use, opened by Update now. The answer at a glance first: how many
// packages and how big the download is, then what kind of change each is.
// Below, every package in its group (upgraded, new, leaving) with its
// versions and size, ticked off as it is installed. At the foot, what to
// do now: Update; while it runs, the step, a bar for how far and the
// steps; at the end, Restart now or Later only when the new system needs a
// restart, else Close. Esc closes it; an update going on keeps going, and
// the Updates panel still shows it.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property bool shown: Updates.windowOpen && onThisScreen
    // A square, as large as reads well, never past the screen.
    readonly property real side: Math.round(Math.min(640, (modelData ? modelData.height : 800) * 0.8, (modelData ? modelData.width : 800) * 0.92))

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
    function first() {
        if (restartNow.visible)
            return restartNow;
        if (startButton.visible)
            return startButton;
        return closeButton;
    }

    readonly property var upgrades: Updates.packages.filter(p => !p.added && !p.dropped)
    readonly property var added: Updates.packages.filter(p => p.added).concat(Updates.also.map(a => ({
                name: a.name,
                size: a.size,
                along: true
            })))
    readonly property var leaving: Updates.packages.filter(p => p.dropped)
    readonly property int count: Updates.packages.length + Updates.also.length
    readonly property string phase: Updates.updating ? "running" : Updates.finished ? (Updates.rebootWhy !== "" ? "restart" : "done") : "ready"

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
        width: win.side
        height: win.side
        frame: true
        // Clicks on the card stay on it.
        MouseArea {
            anchors.fill: parent
        }

        FocusScope {
            anchors.fill: parent
            anchors.margins: 24
            focus: true
            Keys.onEscapePressed: Updates.closeWindow()

            ColumnLayout {
                anchors.fill: parent
                spacing: 14

                // The window's name, and a way out.
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12
                    // The mark alone, in the theme's accent (Saman 2026-12-27).
                    Icon {
                        Layout.alignment: Qt.AlignVCenter
                        name: "download"
                        size: 24
                        color: Theme.accent
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0
                        Label {
                            text: "System update"
                            strong: true
                            font.pixelSize: Math.round(17 * Appearance.textScale)
                        }
                        Label {
                            text: win.phase === "running" ? "A snapshot is taken first; nothing is lost if it stops" : Updates.checked ? "Checked at " + Qt.formatTime(Updates.checkedAt, "HH:mm") : "Checking for updates"
                            small: true
                            color: Theme.muted
                            elide: Text.ElideRight
                            Layout.fillWidth: true
                        }
                    }
                    IconButton {
                        name: "x"
                        label: "Close"
                        onClicked: Updates.closeWindow()
                    }
                }

                // The answer at a glance: how many, and how big.
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: 4
                    spacing: 16
                    ColumnLayout {
                        spacing: 0
                        Label {
                            text: win.count
                            font.pixelSize: Math.round(44 * Appearance.textScale)
                            font.weight: Font.DemiBold
                            font.features: {
                                "tnum": 1
                            }
                        }
                        Label {
                            text: win.count === 1 ? "package" : "packages"
                            small: true
                            color: Theme.muted
                        }
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                    ColumnLayout {
                        spacing: 0
                        visible: Fmt.bytes(Updates.download) !== ""
                        Label {
                            Layout.alignment: Qt.AlignRight
                            text: Fmt.bytes(Updates.download)
                            font.pixelSize: Math.round(44 * Appearance.textScale)
                            font.weight: Font.DemiBold
                            color: Theme.accent
                            font.features: {
                                "tnum": 1
                            }
                        }
                        Label {
                            Layout.alignment: Qt.AlignRight
                            text: "to download"
                            small: true
                            color: Theme.muted
                        }
                    }
                }

                // What kind of change, in counts.
                Flow {
                    Layout.fillWidth: true
                    spacing: 8
                    Repeater {
                        model: [
                            {
                                n: win.upgrades.length,
                                word: "upgraded",
                                ink: Theme.subtext
                            },
                            {
                                n: win.added.length,
                                word: "new",
                                ink: Theme.accent
                            },
                            {
                                n: win.leaving.length,
                                word: "leaving",
                                ink: Theme.danger
                            }
                        ].filter(c => c.n > 0)
                        Rectangle {
                            required property var modelData
                            implicitWidth: chipText.implicitWidth + 20
                            implicitHeight: 26
                            radius: height / 2
                            color: Qt.alpha(modelData.ink, 0.12)
                            Label {
                                id: chipText
                                anchors.centerIn: parent
                                text: modelData.n + " " + modelData.word
                                small: true
                                color: modelData.ink
                            }
                        }
                    }
                }

                Hairline {
                    Layout.fillWidth: true
                }

                // Every package in its group, ticked off as it is installed.
                Flickable {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentHeight: groups.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds
                    ColumnLayout {
                        id: groups
                        width: list.width
                        spacing: 2
                        // While it runs and after: one list, top to bottom
                        // in the order pacman downloads (a few at a time,
                        // the next starting as one ends), each package with
                        // a bar for its own download, then a tick once it
                        // is installed.
                        Repeater {
                            model: win.phase === "ready" ? [] : Fmt.runList(Updates.queue, Updates.packages)
                            Item {
                                id: runRow
                                required property var modelData
                                readonly property var st: Fmt.rowState(modelData.size, Updates.got[modelData.name], Updates.installed[modelData.name] === true || Updates.finished)
                                // The row being downloaded or installed stays in view.
                                onStChanged: if (st.state === "downloading" || (Updates.step === "install" && Updates.stepPackage === modelData.name))
                                    list.contentY = Math.max(0, Math.min(runRow.y + runRow.height - list.height + 8, list.contentHeight - list.height))
                                Layout.fillWidth: true
                                implicitHeight: 36
                                Item {
                                    id: runTick
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.topMargin: 6
                                    width: 14
                                    height: 14
                                    Icon {
                                        anchors.centerIn: parent
                                        visible: runRow.st.state === "installed"
                                        name: "check"
                                        size: 14
                                        color: Theme.success
                                    }
                                    Rectangle {
                                        anchors.centerIn: parent
                                        visible: runRow.st.state !== "installed"
                                        width: 5
                                        height: 5
                                        radius: width / 2
                                        color: runRow.st.state === "waiting" ? Theme.muted : Theme.accent
                                    }
                                }
                                Label {
                                    id: runName
                                    anchors.left: runTick.right
                                    anchors.leftMargin: 10
                                    anchors.top: parent.top
                                    anchors.topMargin: 3
                                    width: Math.min(implicitWidth, parent.width * 0.45)
                                    text: runRow.modelData.name
                                    elide: Text.ElideRight
                                    color: runRow.st.state === "waiting" ? Theme.subtext : Theme.text
                                }
                                Label {
                                    anchors.right: parent.right
                                    anchors.verticalCenter: runName.verticalCenter
                                    anchors.left: runName.right
                                    anchors.leftMargin: 12
                                    horizontalAlignment: Text.AlignRight
                                    text: runRow.modelData.dropped ? "leaves" : runRow.st.state === "installed" ? Fmt.change(runRow.modelData) || Fmt.bytes(runRow.modelData.size) : runRow.st.text
                                    small: true
                                    elide: Text.ElideLeft
                                    color: runRow.st.state === "downloading" ? Theme.accent : Theme.muted
                                    font.features: {
                                        "tnum": 1
                                    }
                                }
                                // Its own download, under its name.
                                Rectangle {
                                    anchors.left: runName.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 4
                                    height: 3
                                    radius: height / 2
                                    color: Theme.raised
                                    // Installed: the tick says it; the bar goes.
                                    visible: !runRow.modelData.dropped && runRow.st.state !== "installed"
                                    Rectangle {
                                        height: parent.height
                                        radius: parent.radius
                                        width: parent.width * runRow.st.fraction
                                        color: runRow.st.state === "downloaded" ? Qt.alpha(Theme.accent, 0.45) : Theme.accent
                                        Behavior on width {
                                            NumberAnimation {
                                                duration: Theme.motionSlow
                                                easing.type: Theme.curve
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        Repeater {
                            model: [
                                {
                                    title: "Upgraded",
                                    rows: win.upgrades
                                },
                                {
                                    title: "New",
                                    rows: win.added
                                },
                                {
                                    title: "Leaving",
                                    rows: win.leaving
                                }
                            ].filter(g => g.rows.length > 0 && win.phase === "ready")
                            ColumnLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: 2
                                Label {
                                    Layout.topMargin: 6
                                    text: modelData.title
                                    small: true
                                    strong: true
                                    color: Theme.subtext
                                }
                                Repeater {
                                    model: modelData.rows
                                    Item {
                                        required property var modelData
                                        readonly property bool ticked: Updates.installed[modelData.name] === true || Updates.finished
                                        Layout.fillWidth: true
                                        implicitHeight: 28
                                        Item {
                                            id: tick
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 14
                                            height: 14
                                            Icon {
                                                anchors.centerIn: parent
                                                visible: tick.parent.ticked
                                                name: "check"
                                                size: 14
                                                color: Theme.success
                                            }
                                            Rectangle {
                                                anchors.centerIn: parent
                                                visible: !tick.parent.ticked
                                                width: 5
                                                height: 5
                                                radius: width / 2
                                                color: Theme.muted
                                            }
                                        }
                                        Label {
                                            id: rowName
                                            anchors.left: tick.right
                                            anchors.leftMargin: 10
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: Math.min(implicitWidth, parent.width * 0.4)
                                            text: modelData.name
                                            elide: Text.ElideRight
                                            color: Theme.text
                                        }
                                        Label {
                                            anchors.left: rowName.right
                                            anchors.leftMargin: 12
                                            anchors.right: rowSize.left
                                            anchors.rightMargin: 12
                                            anchors.verticalCenter: parent.verticalCenter
                                            horizontalAlignment: Text.AlignRight
                                            text: modelData.along ? "comes along" : modelData.added ? "new" : modelData.dropped ? "leaves" : Fmt.change(modelData)
                                            small: true
                                            elide: Text.ElideLeft
                                            color: Theme.muted
                                            font.features: {
                                                "tnum": 1
                                            }
                                        }
                                        Label {
                                            id: rowSize
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: 64
                                            horizontalAlignment: Text.AlignRight
                                            text: Fmt.bytes(modelData.size)
                                            small: true
                                            color: Theme.muted
                                            font.features: {
                                                "tnum": 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Hairline {
                    Layout.fillWidth: true
                }

                // While it runs: the step, how far, and the steps.
                ColumnLayout {
                    Layout.fillWidth: true
                    visible: win.phase === "running"
                    spacing: 8
                    Accessible.role: Accessible.ProgressBar
                    Accessible.name: Fmt.stepTitle(Updates.step)
                    RowLayout {
                        Layout.fillWidth: true
                        Label {
                            Layout.fillWidth: true
                            text: Fmt.stepTitle(Updates.step) + (Updates.step === "install" && Updates.stepPackage !== "" ? "  " + Updates.stepPackage : "")
                            strong: true
                            elide: Text.ElideRight
                        }
                        Label {
                            text: Fmt.stepCount(Updates.step, Updates.stepDone, Updates.stepTotal)
                            small: true
                            color: Theme.muted
                            font.features: {
                                "tnum": 1
                            }
                        }
                    }
                    Rectangle {
                        id: track
                        Layout.fillWidth: true
                        implicitHeight: 8
                        radius: height / 2
                        color: Theme.raised
                        clip: true
                        readonly property bool counted: Updates.stepTotal > 0 && (Updates.step === "download" || Updates.step === "install")
                        Rectangle {
                            visible: track.counted
                            height: parent.height
                            radius: parent.radius
                            width: Math.max(height, parent.width * Fmt.fraction(Updates.stepDone, Updates.stepTotal))
                            color: Theme.accent
                            Behavior on width {
                                NumberAnimation {
                                    duration: Theme.motionSlow
                                    easing.type: Theme.curve
                                }
                            }
                        }
                        Rectangle {
                            id: sweep
                            visible: !track.counted
                            height: parent.height
                            radius: parent.radius
                            width: parent.width * 0.28
                            color: Theme.accent
                            XAnimator on x {
                                running: sweep.visible && win.shown
                                loops: Animation.Infinite
                                from: -sweep.width
                                to: track.width
                                duration: 1400
                                easing.type: Easing.InOutSine
                            }
                        }
                    }
                    Row {
                        spacing: 6
                        Repeater {
                            model: ["Download", "Snapshot", "Install", "Check"]
                            Row {
                                required property string modelData
                                required property int index
                                readonly property int now: Math.max(0, Fmt.stepIndex(Updates.step) - 1)
                                spacing: 6
                                Label {
                                    text: modelData
                                    small: true
                                    strong: index === parent.now
                                    color: index === parent.now ? Theme.accent : index < parent.now ? Theme.subtext : Theme.muted
                                }
                                Label {
                                    visible: index < 3
                                    text: "·"
                                    small: true
                                    color: Theme.muted
                                }
                            }
                        }
                    }
                }

                // What to do now.
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Label {
                        Layout.fillWidth: true
                        text: win.phase === "ready" ? (Updates.error !== "" ? Updates.error : "A snapshot is taken first; you can roll back") : win.phase === "restart" ? Fmt.rebootLine(Updates.rebootWhy) : win.phase === "done" ? "Updated. Everything is up to date." : ""
                        small: true
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        color: Updates.error !== "" && win.phase === "ready" ? Theme.danger : win.phase === "done" ? Theme.success : Theme.muted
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
                        id: closeButton
                        visible: win.phase === "done" || win.phase === "running" || (win.phase === "ready" && win.count === 0)
                        text: win.phase === "running" ? "Hide" : "Close"
                        primary: win.phase === "done"
                        onClicked: Updates.closeWindow()
                    }
                    Button {
                        id: notNow
                        visible: win.phase === "ready" && win.count > 0
                        text: "Not now"
                        onClicked: Updates.closeWindow()
                    }
                    Button {
                        id: startButton
                        visible: win.phase === "ready" && win.count > 0
                        text: "Update"
                        icon: "download"
                        primary: true
                        onClicked: Updates.update()
                    }
                }
            }
        }
    }
}
