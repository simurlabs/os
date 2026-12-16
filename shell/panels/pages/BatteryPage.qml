import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.services
import qs.components

// Battery (ADR 0201), plain and calm (ADR 0200). The answer first: how
// full, and how long it lasts or until full, with the power it draws.
// Then three rows only: the power mode, stopping the charge at 80 percent
// (where the battery allows it), and health, whose numbers open with Enter.
FocusScope {
    id: root
    property Item first: Status.powerProfile !== null ? profile : limitRow
    implicitHeight: col.implicitHeight

    // UPower's whole-machine view, and the laptop's own pack for health.
    readonly property var dev: UPower.displayDevice
    readonly property var pack: UPower.devices.values.find(d => d.isLaptopBattery) ?? null
    readonly property bool upower: dev !== null && dev.ready && dev.isPresent
    readonly property var bat: Status.battery
    readonly property bool has: upower || bat !== null
    readonly property int percent: upower ? Math.round(dev.percentage * 100) : (bat ? bat.percent : 0)
    readonly property bool charging: upower ? dev.state === UPowerDeviceState.Charging : (bat !== null && bat.state === "charging")
    readonly property bool full: upower ? dev.state === UPowerDeviceState.FullyCharged : (bat !== null && bat.state === "full")
    readonly property bool low: percent <= 15 && !charging
    readonly property real watts: upower ? Math.abs(dev.changeRate) : 0
    readonly property int minutes: upower ? Math.round((charging ? dev.timeToFull : dev.timeToEmpty) / 60) : (bat && bat.minutes !== null ? bat.minutes : 0)
    readonly property color level: low ? Theme.danger : (charging ? Theme.success : Theme.text)

    // The answer, in words.
    readonly property string headline: {
        if (root.full) return "Fully charged";
        if (root.minutes <= 0) return root.charging ? "Charging" : "On battery";
        return root.charging ? "Full in " + Format.duration(root.minutes) : Format.duration(root.minutes) + " left";
    }
    readonly property string subline: [
        root.charging ? "Charging" : root.full ? "On power" : "On battery",
        root.watts >= 0.1 ? root.watts.toFixed(1) + " W" : ""
    ].filter(s => s !== "").join(" · ")

    // What UPower knows beyond Quickshell: cycles and the charge limit.
    // Read once when the panel opens and after each change; written through
    // UPower, which asks polkit, never by writing /sys directly.
    readonly property string packPath: pack && pack.nativePath !== "" ? "/org/freedesktop/UPower/devices/battery_" + pack.nativePath : ""
    property int cycles: -1
    property bool limitSupported: false
    property bool limitOn: false
    property int limitEnd: 80
    property bool limitBusy: false
    property bool details: false

    Process {
        id: readExtra
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                const v = text.trim().split("\n").map(l => { try { return JSON.parse(l).data; } catch (e) { return null; } });
                if (v.length < 4) return;
                root.cycles = v[0] !== null && v[0] > 0 ? v[0] : -1;
                root.limitSupported = v[1] === true;
                root.limitOn = v[2] === true;
                if (v[3] > 0 && v[3] <= 100) root.limitEnd = v[3];
            }
        }
    }
    // The command is made when the path is known: a binding can start the
    // process before the pack is found.
    function readMore() {
        if (root.packPath === "" || readExtra.running) return;
        readExtra.command = ["busctl", "--system", "--json=short", "get-property", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "ChargeCycles", "ChargeThresholdSupported", "ChargeThresholdEnabled", "ChargeEndThreshold"];
        readExtra.running = true;
    }
    onPackPathChanged: readMore()
    Component.onCompleted: readMore()

    Process {
        id: setLimit
        property bool want: false
        command: []
        onExited: code => {
            root.limitBusy = false;
            if (code === 0) {
                root.limitOn = setLimit.want;
                limitRow.say(setLimit.want ? "Stops at " + root.limitEnd + "%" : "Charges to 100%");
            } else {
                // Refused (polkit said no, or the firmware): said in red.
                root.limitErr = true;
                limitFail.restart();
            }
        }
    }
    property bool limitErr: false
    Timer { id: limitFail; interval: 2400; onTriggered: root.limitErr = false }
    function toggleLimit() {
        if (root.limitBusy || root.packPath === "") return;
        root.limitBusy = true;
        setLimit.want = !root.limitOn;
        setLimit.command = ["busctl", "--system", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "EnableChargeThreshold", "b", setLimit.want ? "true" : "false"];
        setLimit.running = true;
    }

    // ADR 0200: the keyboard never falls off the panel. A change of mode
    // can redraw the choice under it; the last chosen row takes it back.
    property Item last: null
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === profile || f === limitRow || f === healthRow) root.last = f;
            else if (f === null || f === root) Qt.callLater(() => {
                const t = root.last && root.last.visible ? root.last : root.first;
                if (t && (root.Window.activeFocusItem === null || root.Window.activeFocusItem === root)) t.forceActiveFocus();
            });
        }
    }

    // The keys the chosen row takes.
    readonly property var hints: {
        const h = [];
        if (profile.activeFocus) h.push(["←→", "Mode"]);
        else if (limitRow.activeFocus) h.push(["Enter", root.limitOn ? "Charge to 100%" : "Stop at " + root.limitEnd + "%"]);
        else if (healthRow.activeFocus) h.push(["Enter", root.details ? "Fewer details" : "Details"]);
        h.push(["↑↓", "Choose"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader { Layout.fillWidth: true; Layout.bottomMargin: 6; title: "Battery"; onBack: Ui.back() }

        // No battery: a desktop on a cable, a virtual machine.
        Label {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: !root.has
            text: "This computer runs on mains power."
            color: Theme.subtext
        }

        // The answer first: how full, how long, and the power it draws.
        Item {
            Layout.fillWidth: true
            visible: root.has
            implicitHeight: big.implicitHeight
            Label {
                id: big
                text: root.percent + "%"
                font.pixelSize: Math.round(40 * Appearance.textScale)
                font.weight: Font.DemiBold
                font.features: { "tnum": 1 }
                color: root.low ? Theme.danger : Theme.text
            }
            Column {
                anchors.right: parent.right
                anchors.verticalCenter: big.verticalCenter
                spacing: 2
                Label { anchors.right: parent.right; text: root.headline; color: Theme.text }
                Label { anchors.right: parent.right; text: root.subline; small: true; color: root.charging ? Theme.success : Theme.muted }
            }
        }
        // One clear bar, as the sound bars; a mark where the charge stops.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 6
            Layout.bottomMargin: 12
            visible: root.has
            implicitHeight: 8
            Accessible.role: Accessible.ProgressBar
            Accessible.name: "Battery " + root.percent + " percent"
            Rectangle { anchors.fill: parent; color: Theme.border }
            Rectangle {
                width: parent.width * root.percent / 100
                height: parent.height
                color: root.level
                Behavior on width { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
            }
            Rectangle {
                visible: root.limitOn
                x: parent.width * root.limitEnd / 100 - 1
                y: -3
                width: 2
                height: parent.height + 6
                color: Theme.muted
            }
        }

        // Power mode: three choices, Left and Right.
        Segmented {
            id: profile
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            visible: Status.powerProfile !== null
            label: "Power mode"
            options: Format.profiles
            current: Status.powerProfile || ""
            onChosen: id => Status.setProfile(id)
        }

        PanelRow {
            id: limitRow
            Layout.fillWidth: true
            visible: root.limitSupported
            icon: "shield"
            title: "Stop charging at " + root.limitEnd + "%"
            // Why, for a screen reader; on screen the row stays one line.
            Accessible.description: "Keeps the battery healthy longer. " + value
            value: root.limitErr ? "Not allowed" : root.limitOn ? "On" : "Off"
            valueColor: root.limitErr ? Theme.danger : root.limitOn ? Theme.accent : (selected ? Theme.subtext : Theme.muted)
            armed: root.limitErr
            busy: root.limitBusy
            onActivated: root.toggleLimit()
        }

        PanelRow {
            id: healthRow
            Layout.fillWidth: true
            visible: root.pack !== null && root.pack.healthSupported
            icon: "heart"
            title: "Health"
            detail: root.cycles > 0 ? root.cycles + " cycles" : ""
            value: root.pack ? Math.round(root.pack.healthPercentage) + "%" : ""
            valueColor: root.pack && root.pack.healthPercentage < 70 ? Theme.warning : (selected ? Theme.accent : Theme.subtext)
            onActivated: root.details = !root.details
        }

        // Details, only when asked for.
        GridLayout {
            Layout.fillWidth: true
            Layout.leftMargin: 26
            Layout.topMargin: 2
            visible: root.details && root.pack !== null
            columns: 2
            columnSpacing: 12
            rowSpacing: 4
            Repeater {
                model: root.pack ? [
                    ["Holds", root.pack.energyCapacity.toFixed(1) + " Wh now"],
                    ["Power", root.watts.toFixed(1) + " W " + (root.charging ? "in" : "out")],
                    ["Model", root.pack.model || "Unknown"]
                ] : []
                delegate: Item {
                    required property var modelData
                    Layout.columnSpan: 2
                    Layout.fillWidth: true
                    implicitHeight: 18
                    Label { text: modelData[0]; small: true; color: Theme.muted }
                    Label { anchors.right: parent.right; text: modelData[1]; small: true; color: Theme.subtext; font.features: { "tnum": 1 } }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: root.hints
        }
    }
}
