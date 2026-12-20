import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Updates (ADR 0210), plain and calm (ADR 0200). The answer first: up to
// date, or how many updates wait. Then Update now, Check again, the
// packages, and the earlier systems to roll back to. The password is asked
// by the system (polkit) only when something needs root. U updates, R
// checks again; rolling back takes Enter twice within 3 s.
FocusScope {
    id: root
    property Item first: Updates.packages.length > 0 ? updateRow : checkRow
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
            return Updates.progress !== "" ? Updates.progress : "Taking a snapshot first";
        if (Updates.restart)
            return "The new system starts on the next restart";
        if (Updates.checking)
            return "Checking for updates";
        if (!Updates.checked)
            return "R checks for updates.";
        return "Checked at " + Qt.formatTime(Updates.checkedAt, "HH:mm") + (Updates.packages.length > 0 ? " · a snapshot is taken first" : "");
    }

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
            Updates.update();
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

        PanelRow {
            id: updateRow
            Layout.fillWidth: true
            visible: Updates.packages.length > 0 || Updates.updating
            icon: "download"
            title: Updates.updating ? "Updating" : "Update now"
            value: Updates.updating ? "" : Updates.packages.length + (Updates.packages.length === 1 ? " package" : " packages")
            busy: Updates.updating
            onActivated: Updates.update()
        }
        PanelRow {
            id: restartRow
            Layout.fillWidth: true
            visible: Updates.restart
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
            value: Updates.checking ? "Checking" : ""
            busy: Updates.checking
            onActivated: Updates.check()
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: Updates.packages.length > 0
            text: "Packages"
            note: Updates.packages.length > 8 ? "first 8 of " + Updates.packages.length : ""
        }
        Repeater {
            model: Updates.packages.slice(0, 8)
            Item {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 26
                Label {
                    id: pkgName
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, parent.width * 0.5)
                    text: modelData.name
                    small: true
                    color: Theme.subtext
                }
                Label {
                    anchors.left: pkgName.right
                    anchors.leftMargin: 12
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    horizontalAlignment: Text.AlignRight
                    // A base package every Simurvan system has, added by
                    // this update (ADR 0222).
                    text: modelData.to !== "" ? modelData.from + " → " + modelData.to : modelData.added ? "new: every Simurvan system has it" : modelData.dropped ? "leaves: no longer part of every Simurvan system" : ""
                    small: true
                    elide: Text.ElideLeft
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    color: Theme.muted
                }
            }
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
