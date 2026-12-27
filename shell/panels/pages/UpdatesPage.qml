import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../../services/UpdateLogic.js" as Fmt

// Updates (ADR 0210), plain and calm (ADR 0200). The answer first: up to
// date, or how many updates wait and how much they download (ADR 0338).
// While it updates, the step it is on, with a bar for how far; after it,
// a restart only when the new system needs one, now or later. Then the
// packages, each with what changes and its size, and the earlier systems
// to roll back to. The password is asked
// by the system (polkit) only when something needs root. U updates, R
// checks again; rolling back takes Enter twice within 3 s.
FocusScope {
    id: root
    property Item first: restartCard.visible ? nowButton : Updates.packages.length > 0 ? updateRow : checkRow
    implicitHeight: col.implicitHeight
    property int armedAt: -1      // the earlier system a second Enter rolls back to

    Component.onCompleted: if (!Updates.checked || (new Date() - Updates.checkedAt) > 10 * 60 * 1000)
        Updates.check()

    Connections {
        target: Updates
        // The list came in after the panel opened: Update now is the row to be on.
        function onPackagesChanged() {
            if (Updates.packages.length > 0 && checkRow.activeFocus)
                updateRow.forceActiveFocus();
        }
        // The earlier systems came in: the newest is the row to be on.
        function onSnapshotsLoadedChanged() {
            Qt.callLater(() => {
                const it = snapRows.itemAt(0);
                if (Updates.snapshotsLoaded && it)
                    it.forceActiveFocus();
            });
        }
        // ADR 0338: a restart is needed: the keys are on Restart now.
        function onRestartChanged() {
            if (Updates.restart && !Updates.restartLater)
                Qt.callLater(() => nowButton.forceActiveFocus());
        }
        function onDone(what) {
            summary.say(what === "updated" ? "Updated" : "Rolled back");
        }
    }

    readonly property string headline: {
        if (Updates.updating)
            return "Updating";
        if (Updates.checking && !Updates.checked)
            return "Checking";
        if (Updates.restart)
            return "Restart to finish";
        const n = Updates.packages.length;
        if (!Updates.checked)
            return "Updates";
        return n === 0 ? "Up to date" : n === 1 ? "1 update" : n + " updates";
    }
    readonly property string subline: {
        if (Updates.updating)
            return "A snapshot is taken first; nothing is lost if it stops";
        if (Updates.restart)
            return Fmt.rebootLine(Updates.rebootWhy) || "The new system starts on the next restart";
        if (Updates.checking)
            return "Checking for updates";
        if (!Updates.checked)
            return "R checks for updates.";
        const plan = Updates.packages.length > 0 ? Fmt.planLine(Updates.download, Updates.also.length) : "";
        // The plan when there is one; when it was checked is on Check again.
        return plan !== "" ? plan : "Checked at " + Qt.formatTime(Updates.checkedAt, "HH:mm");
    }
    property bool allPackages: false

    readonly property var hints: {
        const f = root.Window.activeFocusItem;
        const h = [];
        if (f && f.isSnapshot)
            h.push(["Enter", root.armedAt >= 0 ? "Roll back now" : "Roll back"]);
        else if (Updates.packages.length > 0 && !Updates.updating)
            h.push(["U", "Update"]);
        h.push(["R", "Check again"]);
        h.push(["Esc", root.armedAt >= 0 ? "Cancel" : Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    Timer {
        id: disarm
        interval: 3000
        onTriggered: root.armedAt = -1
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_U && Updates.packages.length > 0) {
            Ui.close();
            Updates.openWindow();
            event.accepted = true;
        } else if (event.key === Qt.Key_R) {
            Updates.check();
            event.accepted = true;
        } else if (event.key === Qt.Key_Escape && root.armedAt >= 0) {
            root.armedAt = -1;
            event.accepted = true;
        }
    }

    // ADR 0200: the keyboard never falls off the panel when rows go.
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                Qt.callLater(() => {
                    if (!root.focusInside())
                        (updateRow.visible ? updateRow : checkRow).forceActiveFocus();
                });
        }
    }
    function focusInside() {
        let f = root.Window.activeFocusItem;
        while (f && f !== root)
            f = f.parent;
        return f === root && root.Window.activeFocusItem !== root;
    }

    // "2026-12-16 10:00:00" → "16 Dec, 10:00".
    function when(d) {
        const m = /^(\d+)-(\d+)-(\d+)[ T](\d+):(\d+)/.exec(d || "");
        if (!m)
            return d || "";
        const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
        const year = Number(m[1]) === new Date().getFullYear() ? "" : " " + m[1];
        return Number(m[3]) + " " + months[Number(m[2]) - 1] + year + ", " + m[4] + ":" + m[5];
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            title: "Updates"
            onBack: Ui.back()
        }

        // The answer first.
        Item {
            id: summary
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 8
            implicitHeight: sumName.implicitHeight + sumLine.implicitHeight + 2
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
            Label {
                id: sumName
                anchors.left: parent.left
                anchors.right: parent.right
                text: root.headline
                font.pixelSize: Math.round(24 * Appearance.textScale)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Label {
                id: sumLine
                anchors.top: sumName.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                text: Updates.error !== "" ? Updates.error : summary.said !== "" ? "✓ " + summary.said : root.subline
                small: true
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
                color: Updates.error !== "" ? Theme.danger : summary.said !== "" ? Theme.success : Theme.muted
            }
        }

        // ADR 0338: the step the update is on, how far, and the steps.
        Item {
            id: progressBlock
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: Updates.updating
            implicitHeight: progCol.implicitHeight
            Accessible.role: Accessible.ProgressBar
            Accessible.name: Fmt.stepTitle(Updates.step) + (stepCount.text !== "" ? ", " + stepCount.text : "")
            ColumnLayout {
                id: progCol
                width: parent.width
                spacing: 8
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 12
                    Label {
                        Layout.fillWidth: true
                        text: Fmt.stepTitle(Updates.step)
                        strong: true
                        elide: Text.ElideRight
                    }
                    Label {
                        id: stepCount
                        text: Fmt.stepCount(Updates.step, Updates.stepDone, Updates.stepTotal)
                        small: true
                        color: Theme.muted
                        font.features: {
                            "tnum": 1
                        }
                    }
                }
                // The bar: how far the step is; a step with no count moves.
                Rectangle {
                    id: track
                    Layout.fillWidth: true
                    implicitHeight: 6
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
                        opacity: 0.85
                        XAnimator on x {
                            running: sweep.visible && progressBlock.visible
                            loops: Animation.Infinite
                            from: -sweep.width
                            to: track.width
                            duration: 1400
                            easing.type: Easing.InOutSine
                        }
                    }
                }
                // The package installed last, while it installs.
                Label {
                    Layout.fillWidth: true
                    visible: Updates.step === "install" && Updates.stepPackage !== ""
                    text: Updates.stepPackage
                    small: true
                    color: Theme.muted
                    elide: Text.ElideMiddle
                }
                // The steps: done ones plain, the one now in the accent.
                Row {
                    Layout.fillWidth: true
                    spacing: 6
                    Repeater {
                        model: ["Download", "Snapshot", "Install", "Check"]
                        Row {
                            required property string modelData
                            required property int index
                            // sync counts as the download's start.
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
        }

        // ADR 0338: a restart, only when the new system needs one.
        Rectangle {
            id: restartCard
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: Updates.restart && !Updates.restartLater && !Updates.updating
            implicitHeight: cardCol.implicitHeight + 28
            radius: Theme.radiusSmall
            color: Theme.accentSoft
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.35)
            // One line: the question, then Later and Restart now.
            RowLayout {
                id: cardCol
                anchors.fill: parent
                anchors.margins: 14
                spacing: 8
                Icon {
                    name: "power"
                    size: 18
                    color: Theme.accent
                }
                Label {
                    Layout.fillWidth: true
                    text: "Restart now?"
                    strong: true
                    elide: Text.ElideRight
                }
                Button {
                    id: laterButton
                    text: "Later"
                    onClicked: Updates.later()
                }
                Button {
                    id: nowButton
                    text: "Restart now"
                    primary: true
                    onClicked: Updates.restartNow()
                }
            }
        }

        PanelRow {
            id: updateRow
            Layout.fillWidth: true
            // While it runs, the step above says it all (ADR 0338).
            visible: Updates.packages.length > 0 && !Updates.updating
            icon: "download"
            title: Updates.updating ? "Updating" : "Update now"
            value: Updates.updating ? "" : Fmt.bytes(Updates.download) !== "" ? Fmt.bytes(Updates.download) : Updates.packages.length + (Updates.packages.length === 1 ? " package" : " packages")
            busy: Updates.updating
            // ADR 0338: the update's own window shows what changes first.
            onActivated: {
                Ui.close();
                Updates.openWindow();
            }
        }
        PanelRow {
            id: restartRow
            Layout.fillWidth: true
            visible: Updates.restart && Updates.restartLater
            icon: "power"
            title: "Restart"
            value: "Power panel"
            onActivated: Ui.open("power")
        }
        PanelRow {
            id: checkRow
            Layout.fillWidth: true
            icon: "refresh"
            title: "Check again"
            value: Updates.checking ? "Checking" : Updates.checked && Updates.packages.length > 0 ? Qt.formatTime(Updates.checkedAt, "HH:mm") : ""
            busy: Updates.checking
            onActivated: Updates.check()
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: Updates.packages.length > 0
            text: "Packages"
            note: Updates.packages.length + (Updates.packages.length === 1 ? " package" : " packages")
        }
        // Each package: its name, what changes (new, leaves, or the
        // versions without their release), and what it downloads.
        Repeater {
            model: root.allPackages ? Updates.packages : Updates.packages.slice(0, 8)
            Item {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 26
                readonly property string what: Fmt.change(modelData)
                Label {
                    id: pkgName
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, parent.width * 0.42)
                    text: modelData.name
                    small: true
                    elide: Text.ElideRight
                    color: Theme.subtext
                }
                Label {
                    anchors.left: pkgName.right
                    anchors.leftMargin: 10
                    anchors.right: pkgSize.left
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignRight
                    text: parent.what
                    small: true
                    elide: Text.ElideLeft
                    font.features: {
                        "tnum": 1
                    }
                    color: parent.what === "new" ? Theme.accent : parent.what === "leaves" ? Theme.danger : Theme.muted
                }
                Label {
                    id: pkgSize
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 58
                    horizontalAlignment: Text.AlignRight
                    text: Fmt.bytes(modelData.size)
                    small: true
                    font.features: {
                        "tnum": 1
                    }
                    color: Theme.muted
                }
            }
        }
        PanelRow {
            id: allRow
            Layout.fillWidth: true
            visible: Updates.packages.length > 8
            icon: "layout-grid"
            title: root.allPackages ? "Show fewer" : "Show all " + Updates.packages.length
            onActivated: root.allPackages = !root.allPackages
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 6
            text: "Earlier systems"
            note: Updates.snapshotsLoaded ? "from the next boot" : ""
        }
        PanelRow {
            id: showRow
            Layout.fillWidth: true
            visible: !Updates.snapshotsLoaded
            icon: "history"
            title: "Show earlier systems"
            value: Updates.loadingSnapshots ? "Asking" : "Password"
            busy: Updates.loadingSnapshots
            onActivated: Updates.loadSnapshots()
        }
        Label {
            Layout.fillWidth: true
            visible: Updates.snapshotsLoaded && Updates.earlier.length === 0
            text: "None yet. The system before each update shows here."
            small: true
            color: Theme.muted
            wrapMode: Text.Wrap
        }
        Repeater {
            id: snapRows
            model: Updates.earlier.slice(0, 6)
            PanelRow {
                id: snap
                required property var modelData
                readonly property bool isSnapshot: true
                Layout.fillWidth: true
                readonly property bool installed: modelData.description === "Simurvan as installed"
                icon: installed ? "home" : "rotate"
                title: installed ? "As installed" : "Before the update"
                detail: root.when(modelData.date)
                armed: root.armedAt === modelData.number
                busy: Updates.rollingBack === modelData.number
                value: armed ? "Enter again to roll back" : ""
                valueColor: Theme.danger
                onActivated: {
                    if (root.armedAt === modelData.number) {
                        root.armedAt = -1;
                        disarm.stop();
                        Updates.rollback(modelData.number);
                    } else {
                        root.armedAt = modelData.number;
                        disarm.restart();
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: root.hints
        }
    }
}
