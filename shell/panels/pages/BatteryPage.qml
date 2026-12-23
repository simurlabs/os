import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.services
import qs.components
import "../../services/Battery.js" as Battery

// Battery (ADR 0201, ADR 0215), plain and calm (ADR 0200). The answer
// first: how long, in words, and under it the percent, the clock time it
// lasts until or fills by, and the power flowing; low is said with what to
// do. Then the charge, the last day (ADR 0277) as a graph with the time on
// power shaded, the power mode with one line on what it does, Automatic
// (ADR 0261: the mode follows the charger and the battery) as a switch,
// stopping the charge at 80 percent as a switch (where the battery allows
// it), and health as a word, whose numbers open with Enter.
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
    readonly property bool plugged: upower ? !UPower.onBattery : (bat !== null && bat.state !== "discharging")
    readonly property color level: low ? Theme.danger : (charging ? Theme.success : Theme.text)

    // The answer, in words (shell/services/Battery.js). The clock moves on
    // once a minute so "until about" stays true.
    property real now: Date.now()
    Timer { interval: 60000; running: true; repeat: true; onTriggered: root.now = Date.now() }
    readonly property var state: ({ percent: root.percent, charging: root.charging, full: root.full, plugged: root.plugged,
        minutes: root.minutes, watts: root.watts, limit: root.limitOn ? root.limitEnd : 0 })
    readonly property string headline: Battery.headline(root.state)
    readonly property string subline: Battery.subline(root.state, root.now)
    readonly property string warning: Battery.warning(root.percent, root.charging, root.plugged)

    // The last 24 hours (ADR 0277): a whole day shows the charge, the
    // night on the charger and the day on battery in one look. From
    // UPower's own history (read when the panel
    // opens and every five minutes while it is open).
    readonly property int hours: 24
    property var history: []
    Process {
        id: readHistory
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const end = Math.floor(Date.now() / 1000);
                    root.history = Battery.historyPoints(JSON.parse(text).data[0], end - root.hours * 3600, end);
                } catch (e) {
                    root.history = [];
                }
            }
        }
    }
    function readPast() {
        if (root.packPath === "" || readHistory.running) return;
        readHistory.command = ["busctl", "--system", "--json=short", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "GetHistory", "suu", "charge", String(root.hours * 3600), "144"];
        readHistory.running = true;
    }
    Timer { interval: 300000; running: true; repeat: true; onTriggered: root.readPast() }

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
    onPackPathChanged: { readMore(); readPast(); }
    Component.onCompleted: { readMore(); readPast(); }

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
                root.refuse(limitRow);
            }
        }
    }
    // A change refused (polkit said no, or the firmware): said in red on
    // its row for a moment.
    property Item refused: null
    Timer { id: refusal; interval: 2400; onTriggered: root.refused = null }
    function refuse(row) {
        root.refused = row;
        refusal.restart();
    }
    function toggleLimit() {
        if (root.limitBusy || root.packPath === "") return;
        root.limitBusy = true;
        setLimit.want = !root.limitOn;
        setLimit.command = ["busctl", "--system", "call", "org.freedesktop.UPower", root.packPath,
            "org.freedesktop.UPower.Device", "EnableChargeThreshold", "b", setLimit.want ? "true" : "false"];
        setLimit.running = true;
    }

    // Automatic power profiles (ADR 0261): the machine's setting, through
    // pkexec. A mode picked while it is on holds until the power changes.
    readonly property var auto: Status.powerAuto
    readonly property bool held: Battery.held(root.auto, Status.powerProfile)
    property bool autoBusy: false
    function toggleAuto() {
        if (root.autoBusy || root.auto === null) return;
        root.autoBusy = true;
        const on = !root.auto.on;
        Status.setPowerAuto(on, ok => {
            root.autoBusy = false;
            if (ok) autoRow.say(on ? "Follows the power" : "You choose the mode");
            else root.refuse(autoRow);
        });
    }

    // ADR 0200: the keyboard never falls off the panel. A change of mode
    // can redraw the choice under it; the last chosen row takes it back.
    property Item last: null
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === profile || f === autoRow || f === limitRow || f === healthRow) root.last = f;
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
        else if (autoRow.activeFocus) h.push(["Enter", root.auto && root.auto.on ? "Choose by hand" : "Follow the power"]);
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

        // The answer first: how long, in words; the percent, the clock time
        // and the power under it; low said with what to do.
        Column {
            Layout.fillWidth: true
            visible: root.has
            spacing: 2
            Label {
                width: parent.width
                text: root.headline
                elide: Text.ElideRight
                font.pixelSize: Math.round(26 * Appearance.textScale)
                font.weight: Font.DemiBold
                font.features: { "tnum": 1 }
                color: root.low ? Theme.danger : Theme.text
            }
            Label {
                width: parent.width
                text: root.subline
                small: true
                font.features: { "tnum": 1 }
                color: root.charging ? Theme.success : Theme.muted
            }
            Label {
                width: parent.width
                visible: root.warning !== ""
                text: root.warning
                small: true
                color: Theme.danger
            }
        }
        // One clear bar, as the sound bars; a mark where the charge stops.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 10
            Layout.bottomMargin: 4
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

        // The last day: the charge as a line, the time on power
        // shaded, and the stop mark when the limit is on.
        Item {
            id: past
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 10
            visible: root.has && root.history.length > 1
            implicitHeight: 70
            Accessible.role: Accessible.Graphic
            Accessible.name: "Battery charge over the last " + root.hours + " hours"
            Canvas {
                id: graph
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 52
                property var pts: root.history
                property bool limit: root.limitOn
                onPtsChanged: requestPaint()
                onLimitChanged: requestPaint()
                onWidthChanged: requestPaint()
                onPaint: {
                    const c = getContext("2d");
                    c.reset();
                    const w = width, h = height, p = pts;
                    if (!p || p.length < 2) return;
                    // On power: soft green stretches behind the line.
                    c.fillStyle = Qt.alpha(Theme.success, 0.12);
                    for (const sp of Battery.chargingSpans(p)) c.fillRect(sp[0] * w, 0, Math.max(1, (sp[1] - sp[0]) * w), h);
                    // Quarter lines.
                    c.strokeStyle = Qt.alpha(Theme.border, 0.8);
                    c.lineWidth = 1;
                    for (const q of [0.5]) { c.beginPath(); c.moveTo(0, h * q); c.lineTo(w, h * q); c.stroke(); }
                    if (limit) {
                        c.setLineDash([3, 3]);
                        c.strokeStyle = Theme.muted;
                        c.beginPath(); c.moveTo(0, h * (1 - root.limitEnd / 100)); c.lineTo(w, h * (1 - root.limitEnd / 100)); c.stroke();
                        c.setLineDash([]);
                    }
                    // The area under the charge, then the line.
                    c.beginPath();
                    c.moveTo(p[0].x * w, h);
                    for (const q of p) c.lineTo(q.x * w, h - q.y * (h - 2));
                    c.lineTo(p[p.length - 1].x * w, h);
                    c.closePath();
                    c.fillStyle = Qt.alpha(Theme.accent, 0.14);
                    c.fill();
                    c.beginPath();
                    for (let i = 0; i < p.length; i++) {
                        const x = p[i].x * w, y = h - p[i].y * (h - 2);
                        if (i === 0) c.moveTo(x, y); else c.lineTo(x, y);
                    }
                    c.strokeStyle = Theme.accent;
                    c.lineWidth = 1.5;
                    c.stroke();
                }
            }
            Label { anchors.left: parent.left; anchors.bottom: parent.bottom; text: root.hours + " hours ago"; small: true; color: Theme.muted }
            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                text: "■ on power"
                small: true
                color: Theme.success
                opacity: 0.8
                visible: Battery.chargingSpans(root.history).length > 0
            }
            Label { anchors.right: parent.right; anchors.bottom: parent.bottom; text: "now"; small: true; color: Theme.muted }
        }

        // Power mode: three choices, Left and Right.
        Segmented {
            id: profile
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            visible: Status.powerProfile !== null
            label: "Power mode"
            options: Format.profiles.filter(p => p.id !== "performance" || Status.hasPerformance)
            current: Status.powerProfile || ""
            onChosen: id => Status.setProfile(id)
        }
        // What the chosen mode does, in one line.
        Label {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: Status.powerProfile !== null
            text: Battery.modeLine(Status.powerProfile || "", root.held)
            small: true
            color: Theme.muted
        }

        PanelRow {
            id: autoRow
            Layout.fillWidth: true
            visible: root.auto !== null
            icon: "battery-charging"
            title: "Automatic"
            detail: "Follows the charger"
            Accessible.description: "Performance on the charger, balanced on battery, power saver at 20% or less. " + (root.auto && root.auto.on ? "On" : "Off")
            value: root.refused === autoRow ? "Not allowed" : ""
            valueColor: Theme.danger
            Toggle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                // Out of the way of a refusal and of what just happened.
                visible: root.refused !== autoRow && autoRow.said === ""
                label: "Automatic power mode"
                activeFocusOnTab: false
                on: root.auto !== null && root.auto.on
                onToggled: root.toggleAuto()
            }
            armed: root.refused === autoRow
            busy: root.autoBusy
            onActivated: root.toggleAuto()
        }

        PanelRow {
            id: limitRow
            Layout.fillWidth: true
            visible: root.limitSupported
            icon: "shield"
            title: "Stop at " + root.limitEnd + "%"
            detail: "Keeps the battery healthy"
            Accessible.description: "Keeps the battery healthy longer. " + (root.limitOn ? "On" : "Off")
            // A switch, like every on and off in the panels; a refusal is
            // said in red in its place.
            value: root.refused === limitRow ? "Not allowed" : ""
            valueColor: Theme.danger
            Toggle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: root.refused !== limitRow && limitRow.said === ""
                label: "Stop charging at " + root.limitEnd + "%"
                activeFocusOnTab: false
                on: root.limitOn
                onToggled: root.toggleLimit()
            }
            armed: root.refused === limitRow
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
            value: root.pack ? Battery.healthWord(root.pack.healthPercentage) + " · " + Math.round(root.pack.healthPercentage) + "%" : ""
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
                    ["Holds", root.pack.energyCapacity.toFixed(1) + " Wh" + (root.pack.healthPercentage > 0 ? " of " + (root.pack.energyCapacity * 100 / root.pack.healthPercentage).toFixed(1) + " Wh new" : " now")],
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
