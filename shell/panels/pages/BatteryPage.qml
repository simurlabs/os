import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.services
import qs.components
import "../../services/Battery.js" as Battery

// Battery (ADR 0201, ADR 0286): only what a person needs, nothing more.
// The percent, large, and beside it how long and until when; the last
// day as one quiet curve; the power mode; how far it charges. Health is
// said only when the battery is worn. Every word earns its place.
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
    Timer {
        interval: 60000
        running: true
        repeat: true
        onTriggered: root.now = Date.now()
    }
    readonly property var state: ({
            percent: root.percent,
            charging: root.charging,
            full: root.full,
            plugged: root.plugged,
            minutes: root.minutes,
            watts: root.watts,
            limit: root.limitOn ? root.limitEnd : 0
        })
    readonly property string headline: Battery.headline(root.state)
    readonly property string clock: Battery.clockLine(root.state, root.now)
    readonly property string warning: Battery.warning(root.percent, root.charging, root.plugged)

    // The last 24 hours (ADR 0277, ADR 0286): the charge as one curve,
    // from UPower's own history, read when the panel opens and every five
    // minutes while it is open.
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
        if (root.packPath === "" || readHistory.running)
            return;
        readHistory.command = ["busctl", "--system", "--json=short", "call", "org.freedesktop.UPower", root.packPath, "org.freedesktop.UPower.Device", "GetHistory", "suu", "charge", String(root.hours * 3600), "144"];
        readHistory.running = true;
    }
    Timer {
        interval: 300000
        running: true
        repeat: true
        onTriggered: root.readPast()
    }

    // What UPower knows beyond Quickshell: the charge limit.
    // Read once when the panel opens and after each change; written through
    // UPower, which asks polkit, never by writing /sys directly.
    readonly property string packPath: pack && pack.nativePath !== "" ? "/org/freedesktop/UPower/devices/battery_" + pack.nativePath : ""
    property bool limitSupported: false
    property bool limitOn: false
    property int limitEnd: 80

    Process {
        id: readExtra
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                const v = text.trim().split("\n").map(l => {
                    try {
                        return JSON.parse(l).data;
                    } catch (e) {
                        return null;
                    }
                });
                if (v.length < 3)
                    return;
                root.limitSupported = v[0] === true;
                root.limitOn = v[1] === true;
                if (v[2] > 0 && v[2] <= 100)
                    root.limitEnd = v[2];
            }
        }
    }
    // The command is made when the path is known: a binding can start the
    // process before the pack is found.
    function readMore() {
        if (root.packPath === "" || readExtra.running)
            return;
        readExtra.command = ["busctl", "--system", "--json=short", "get-property", "org.freedesktop.UPower", root.packPath, "org.freedesktop.UPower.Device", "ChargeThresholdSupported", "ChargeThresholdEnabled", "ChargeEndThreshold"];
        readExtra.running = true;
    }
    onPackPathChanged: {
        readMore();
        readPast();
    }
    Component.onCompleted: {
        readMore();
        readPast();
    }

    // The limit's three ways (ADR 0278), through ChargeOnce, which also
    // puts the limit back after "100% once" while the panel is closed.
    readonly property string limitMode: Battery.limitMode(root.limitOn, ChargeOnce.active)
    property string limitWords: ""
    Timer {
        id: limitWordsTimer
        interval: 2400
        onTriggered: root.limitWords = ""
    }
    Connections {
        target: ChargeOnce
        function onDone(ok, mode) {
            if (ok)
                root.limitOn = mode === "limit";
            root.limitWords = ok ? Battery.limitSaid(mode, root.limitEnd) : "Not allowed";
            limitWordsTimer.restart();
            root.readMore();
        }
    }
    function chooseLimit(mode) {
        if (mode !== root.limitMode)
            ChargeOnce.choose(mode);
    }
    // A change refused (polkit said no, or the firmware): said in red on
    // its row for a moment.
    property Item refused: null
    Timer {
        id: refusal
        interval: 2400
        onTriggered: root.refused = null
    }
    function refuse(row) {
        root.refused = row;
        refusal.restart();
    }

    // Automatic power profiles (ADR 0261): the machine's setting, through
    // pkexec. A mode picked while it is on holds until the power changes.
    readonly property var auto: Status.powerAuto
    readonly property bool held: Battery.held(root.auto, Status.powerProfile)
    property bool autoBusy: false
    function toggleAuto() {
        if (root.autoBusy || root.auto === null)
            return;
        root.autoBusy = true;
        const on = !root.auto.on;
        Status.setPowerAuto(on, ok => {
            root.autoBusy = false;
            if (ok)
                autoRow.say(on ? "Follows the power" : "You choose the mode");
            else
                root.refuse(autoRow);
        });
    }

    // ADR 0200: the keyboard never falls off the panel. A change of mode
    // can redraw the choice under it; the last chosen row takes it back.
    property Item last: null
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === profile || f === autoRow || f === limitRow)
                root.last = f;
            else if (f === null || f === root)
                Qt.callLater(() => {
                    const t = root.last && root.last.visible ? root.last : root.first;
                    if (t && (root.Window.activeFocusItem === null || root.Window.activeFocusItem === root))
                        t.forceActiveFocus();
                });
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        // The title only when there is a way back (opened from another
        // page); from the bar, the percent is the title.
        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            visible: showBack
            title: "Battery"
            onBack: Ui.back()
        }

        // No battery: a desktop on a cable, a virtual machine.
        Label {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: !root.has
            text: "This computer runs on mains power."
            color: Theme.subtext
        }

        // The answer: the percent, large; how long and until when beside it.
        Item {
            id: hero
            Layout.fillWidth: true
            visible: root.has
            implicitHeight: big.implicitHeight
            Accessible.role: Accessible.StaticText
            // The same urgent advice the eye reads ("Plug in now").
            Accessible.name: root.percent + " percent. " + (root.warning !== "" ? root.warning + ". " : "") + root.headline + (root.clock !== "" ? ". " + root.clock : "")
            Row {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: 3
                Label {
                    id: big
                    text: root.percent
                    font.pixelSize: Math.round(40 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    font.features: {
                        "tnum": 1
                    }
                    color: root.low ? Theme.danger : Theme.text
                }
                Label {
                    anchors.baseline: big.baseline
                    text: "%"
                    font.pixelSize: Math.round(18 * Appearance.textScale)
                    font.weight: Font.DemiBold
                    color: root.low ? Theme.danger : (root.charging ? Theme.success : Theme.accent)
                }
                Icon {
                    anchors.verticalCenter: big.verticalCenter
                    visible: root.charging
                    name: "zap"
                    size: 16
                    color: Theme.success
                }
            }
            Column {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Label {
                    anchors.right: parent.right
                    text: root.warning !== "" ? root.warning : root.headline
                    strong: true
                    font.features: {
                        "tnum": 1
                    }
                    color: root.warning !== "" ? Theme.danger : (root.charging ? Theme.success : Theme.text)
                }
                Label {
                    anchors.right: parent.right
                    visible: text !== ""
                    text: root.warning !== "" ? root.headline : root.clock
                    small: true
                    font.features: {
                        "tnum": 1
                    }
                    color: Theme.muted
                }
            }
        }

        // The last day as one smooth curve ending at now: the charge on
        // battery in the accent, on power in green, each over a soft wash
        // that fades to nothing; where charging stops, a faint dashed line;
        // now, a dot with a soft halo. No axes, no words. Before UPower has
        // a history, one slim bar.
        Item {
            id: past
            Layout.fillWidth: true
            Layout.topMargin: 16
            visible: root.has
            readonly property var pts: Battery.soften(Battery.withNow(root.history, root.percent, root.charging || root.plugged), 3)
            implicitHeight: pts.length > 1 ? 72 : 4
            Accessible.role: Accessible.Graphic
            Accessible.name: "Battery " + root.percent + " percent; charge over the last " + root.hours + " hours"
            Rectangle {
                anchors.fill: parent
                visible: past.pts.length <= 1
                radius: Math.min(height / 2, Theme.radiusSmall)
                color: Theme.border
                Rectangle {
                    width: parent.width * root.percent / 100
                    height: parent.height
                    radius: Math.min(height / 2, Theme.radiusSmall)
                    color: root.low ? Theme.danger : (root.charging ? Theme.success : Theme.accent)
                    Behavior on width {
                        NumberAnimation {
                            duration: Theme.motion
                            easing.type: Easing.OutCubic
                        }
                    }
                }
                Rectangle {
                    visible: root.limitOn
                    x: Math.round(parent.width * root.limitEnd / 100) - 1
                    y: -3
                    width: 2
                    height: parent.height + 6
                    radius: Math.min(width / 2, Theme.radiusSmall)
                    color: Theme.muted
                    opacity: 0.7
                }
            }
            Canvas {
                id: graph
                anchors.fill: parent
                visible: past.pts.length > 1
                antialiasing: true
                property var pts: past.pts
                property bool limit: root.limitOn
                property color line: root.low ? Theme.danger : Theme.accent
                property color power: Theme.success
                onPtsChanged: requestPaint()
                onLimitChanged: requestPaint()
                onWidthChanged: requestPaint()
                onLineChanged: requestPaint()
                onPaint: {
                    const c = getContext("2d");
                    c.reset();
                    const p = pts;
                    if (!p || p.length < 2)
                        return;
                    // Room for the dot's halo at the right, the top and the
                    // bottom, so it is whole at 100% and at 0%.
                    const r = 8, a = Battery.plotArea(width, height, r), w = a.w, top = a.top;
                    const X = x => x * w, Y = y => top + (1 - y) * (a.bottom - top);
                    const segs = Battery.smoothSegments(p);
                    const curve = () => {
                        c.moveTo(X(segs[0][0]), Y(segs[0][1]));
                        for (const s of segs)
                            c.bezierCurveTo(X(s[2]), Y(s[3]), X(s[4]), Y(s[5]), X(s[6]), Y(s[7]));
                    };
                    const area = () => {
                        c.beginPath();
                        curve();
                        c.lineTo(X(1), height);
                        c.lineTo(X(p[0].x), height);
                        c.closePath();
                    };
                    const wash = col => {
                        const g = c.createLinearGradient(0, top, 0, height);
                        g.addColorStop(0, Qt.alpha(col, 0.42));
                        g.addColorStop(0.6, Qt.alpha(col, 0.10));
                        g.addColorStop(1, Qt.alpha(col, 0));
                        return g;
                    };
                    const spans = Battery.chargingSpans(p);
                    const clipSpans = () => {
                        c.beginPath();
                        for (const sp of spans)
                            c.rect(X(sp[0]), 0, Math.max(1, X(sp[1]) - X(sp[0])), height);
                        c.clip();
                    };
                    // The wash under the curve, green where it was on power.
                    area();
                    c.fillStyle = wash(line);
                    c.fill();
                    if (spans.length > 0) {
                        c.save();
                        clipSpans();
                        area();
                        c.fillStyle = wash(power);
                        c.fill();
                        c.restore();
                    }
                    if (limit) {
                        const ly = Math.round(Y(root.limitEnd / 100)) + 0.5;
                        c.setLineDash([2, 4]);
                        c.strokeStyle = Qt.alpha(Theme.muted, 0.45);
                        c.lineWidth = 1;
                        c.beginPath();
                        c.moveTo(0, ly);
                        c.lineTo(w, ly);
                        c.stroke();
                        c.setLineDash([]);
                    }
                    // The curve: older hours fade back, now is brightest;
                    // under it a soft glow; on power, the same in green.
                    const ink = col => {
                        const g = c.createLinearGradient(0, 0, w, 0);
                        g.addColorStop(0, Qt.alpha(col, 0.45));
                        g.addColorStop(0.7, Qt.alpha(col, 0.9));
                        g.addColorStop(1, col);
                        return g;
                    };
                    const stroke = col => {
                        c.lineWidth = 6;
                        c.strokeStyle = Qt.alpha(col, 0.14);
                        c.beginPath();
                        curve();
                        c.stroke();
                        c.lineWidth = 2.25;
                        c.strokeStyle = ink(col);
                        c.beginPath();
                        curve();
                        c.stroke();
                    };
                    c.lineJoin = "round";
                    c.lineCap = "round";
                    stroke(line);
                    if (spans.length > 0) {
                        c.save();
                        clipSpans();
                        stroke(power);
                        c.restore();
                    }
                    // Now: a dot in a soft halo, ringed by the panel's colour.
                    const e = p[p.length - 1], ex = X(e.x), ey = Y(e.y);
                    // The dot takes the colour the curve ends in: both read
                    // the last point (on power while charging or plugged in).
                    const now = e.charging ? power : line;
                    c.beginPath();
                    c.arc(ex, ey, 7.5, 0, Math.PI * 2);
                    c.fillStyle = Qt.alpha(now, 0.18);
                    c.fill();
                    c.beginPath();
                    c.arc(ex, ey, 4.5, 0, Math.PI * 2);
                    c.fillStyle = Theme.surface;
                    c.fill();
                    c.beginPath();
                    c.arc(ex, ey, 3, 0, Math.PI * 2);
                    c.fillStyle = now;
                    c.fill();
                }
            }
        }

        // ADR 0290: a hairline between the panel's parts.
        Hairline {
            Layout.topMargin: 14
            visible: root.has || Status.powerProfile !== null
        }
        // Power mode: a few short choices, Left and Right.
        Segmented {
            id: profile
            Layout.fillWidth: true
            Layout.topMargin: 18
            visible: Status.powerProfile !== null
            label: "Power mode"
            options: Battery.modeOptions(Status.hasPerformance)
            current: Status.powerProfile || ""
            Accessible.description: Battery.modeLine(Status.powerProfile || "", root.held)
            onChosen: id => Status.setProfile(id)
        }

        PanelRow {
            id: autoRow
            Layout.fillWidth: true
            Layout.topMargin: 4
            visible: root.auto !== null
            icon: "battery-charging"
            title: "Automatic"
            detail: root.held ? "Paused until the power changes" : ""
            Accessible.description: "Performance on the charger, balanced on battery, power saver at 20% or less. " + (root.auto && root.auto.on ? "On" : "Off")
            value: root.refused === autoRow ? "Not allowed" : ""
            valueColor: Theme.danger
            Toggle {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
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

        // How far it charges (ADR 0278): to the limit, 100% once, or 100%;
        // a change, or a refusal, is said in its place for a moment.
        Segmented {
            id: limitRow
            Layout.fillWidth: true
            Layout.topMargin: 8
            visible: root.limitSupported
            label: "Charge up to"
            options: Battery.chargeOptions(root.limitEnd)
            current: root.limitMode
            // ChargeOnce's own state: a restore the watcher runs while the
            // panel is open, or a change from before it opened, holds it too.
            enabled: !ChargeOnce.busy
            onChosen: id => root.chooseLimit(id)
        }
        Label {
            Layout.fillWidth: true
            Layout.topMargin: 6
            visible: root.limitWords !== ""
            text: root.limitWords
            small: true
            color: root.limitWords === "Not allowed" ? Theme.danger : Theme.subtext
        }

        // Health, only when it matters.
        Row {
            Layout.fillWidth: true
            Layout.topMargin: 14
            visible: worn.text !== ""
            spacing: 8
            Icon {
                anchors.verticalCenter: parent.verticalCenter
                name: "heart"
                size: 14
                color: Theme.warning
            }
            Label {
                id: worn
                anchors.verticalCenter: parent.verticalCenter
                text: root.pack && root.pack.healthSupported ? Battery.wornLine(root.pack.healthPercentage) : ""
                small: true
                color: Theme.warning
            }
        }
    }
}
