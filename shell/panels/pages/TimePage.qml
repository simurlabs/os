import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "../../services/TimeZones.js" as Zones

// Date and time (ADR 0218): the time zone now and whether the clock
// follows the network, Set time from network, and the zones to choose from,
// found by typing a city. Enter sets the chosen zone; the system asks for
// the password (polkit). Up and Down move through the list.
FocusScope {
    id: root
    property Item first: field
    readonly property int preferredWidth: 440
    implicitHeight: col.implicitHeight
    property int current: 0
    readonly property var found: Zones.search(System.zones, field.text, 6, System.timezone)
    property date now: new Date()

    Component.onCompleted: System.loadTime()
    onFoundChanged: root.current = 0

    // The clock here is this zone's: Qt reads the zone again on each tick.
    Timer {
        interval: 20000
        running: true
        repeat: true
        onTriggered: root.now = new Date()
    }
    Connections {
        target: System
        function onTimezoneChanged() {
            root.now = new Date();
        }
    }

    function choose(zone) {
        if (!zone || zone === System.timezone)
            return;
        System.run("timezone", zone);
    }

    Keys.onPressed: event => {
        const k = event.key;
        if (k === Qt.Key_Down && root.found.length > 0) {
            root.current = Math.min(root.current + 1, root.found.length - 1);
        } else if (k === Qt.Key_Up && root.found.length > 0) {
            root.current = Math.max(root.current - 1, 0);
        } else if ((k === Qt.Key_Return || k === Qt.Key_Enter) && field.activeFocus) {
            root.choose(root.found[root.current]);
        } else if (k === Qt.Key_N && (event.modifiers & Qt.ControlModifier)) {
            System.run("time-sync");
        } else {
            return;
        }
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            title: "Time zone"
            onBack: Ui.back()
        }

        // The answer first.
        Column {
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 8
            spacing: 2
            Label {
                width: parent.width
                text: System.timezone !== "" ? Zones.city(System.timezone) + " · " + Qt.formatTime(root.now, "HH:mm") : (System.timeLoaded ? "No time zone set" : "Reading the clock")
                font.pixelSize: Math.round(24 * Appearance.textScale)
                strong: true
            }
            Label {
                width: parent.width
                text: !System.timeLoaded ? "" : System.ntp ? (System.synced ? "Set from the network" : "Follows the network; not set yet") : "Set by hand; the network is not asked"
                small: true
                color: Theme.muted
            }
        }

        PanelRow {
            id: syncRow
            Layout.fillWidth: true
            icon: "clock"
            title: "Set time from network"
            value: System.busy === "time-sync" ? "" : "Ctrl+N"
            busy: System.busy === "time-sync"
            onActivated: System.run("time-sync")
        }

        Field {
            id: field
            Layout.fillWidth: true
            Layout.topMargin: 8
            placeholder: "Type a city: Tehran, Berlin, New York"
            forwardKeys: [root]
            onAccepted: root.choose(root.found[root.current])
        }

        Repeater {
            model: root.found
            delegate: ListRow {
                required property var modelData
                required property int index
                Layout.fillWidth: true
                title: Zones.city(modelData)
                detail: Zones.region(modelData)
                current: modelData === System.timezone
                busy: System.busy === "timezone" && index === root.current
                color: index === root.current && field.activeFocus ? Theme.raised : (current ? Theme.accentSoft : "transparent")
                onActivated: {
                    root.current = index;
                    root.choose(modelData);
                }
            }
        }
        Label {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: System.timeLoaded && root.found.length === 0
            text: "No time zone matches “" + field.text + "”."
            color: Theme.muted
            horizontalAlignment: Text.AlignHCenter
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["↑↓", "Move"], ["Enter", "Set"], ["Ctrl+N", "From network"], ["Esc", "Close"]]
        }
    }
}
