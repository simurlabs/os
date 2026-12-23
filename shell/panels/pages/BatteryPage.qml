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

    // The last 24 hours (ADR 0277, ADR 0286): UPower's own history, read
    // when the panel opens and every five minutes while it is open. ADR
    // 0292: the view shows the last 6 or 24 hours of that one read, so the
    // range switch answers at once.
    readonly property int span: 24
    property int hours: 24
    property var rows: []
    property real readAt: 0
    readonly property var history: Battery.historyPoints(root.rows, root.readAt - root.hours * 3600, root.readAt)
    // #346 review: any reading in the whole read, so the range switch
    // stays when the range chosen has none.
    readonly property bool anyPast: Battery.historyPoints(root.rows, root.readAt - root.span * 3600, root.readAt).length > 0
    // #346 review: the readout's clock is the live one (moves each
    // minute), so "Yesterday" is right just after midnight too.
    readonly property real nowS: Math.floor(root.now / 1000)
    Process {
        id: readHistory
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.rows = JSON.parse(text).data[0];
                    root.readAt = Math.floor(Date.now() / 1000);
                } catch (e) {
                    root.rows = [];
                }
            }
        }
    }
    function readPast() {
        if (root.packPath === "" || readHistory.running)
            return;
        readHistory.command = ["busctl", "--system", "--json=short", "call", "org.freedesktop.UPower", root.packPath, "org.freedesktop.UPower.Device", "GetHistory", "suu", "charge", String(root.span * 3600), "144"];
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
            if (f === profile || f === autoRow || f === limitRow || f === past || f === range)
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
            implicitHeight: Math.max(big.implicitHeight, glyph.height)
            Accessible.role: Accessible.StaticText
            // The same urgent advice the eye reads ("Plug in now").
            Accessible.name: root.percent + " percent. " + (root.warning !== "" ? root.warning + ". " : "") + root.headline + (root.clock !== "" ? ". " + root.clock : "")
            // ADR 0295: the panel opens on its own icon, large: the bar's
            // battery, filled to its charge, a bolt on the charger.
            BatteryIcon {
                id: glyph
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                size: 44
                percent: root.percent
                charging: root.charging
                plugged: Status.plugged
                color: root.low ? Theme.danger : Theme.text
                boltColor: root.low && !root.charging ? Theme.danger : Theme.success
            }
            Row {
                anchors.left: glyph.right
                anchors.leftMargin: 12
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

        // ADR 0296 (Saman, 2026-12-24): under the answer, the charge as one
        // slim bar filled to the percent: the accent on battery, green on
        // power, red when low; a fine notch where charging stops.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 14
            visible: root.has
            implicitHeight: 6
            Rectangle {
                anchors.fill: parent
                radius: height / 2
                color: Qt.alpha(Theme.text, 0.08)
            }
            Rectangle {
                height: parent.height
                width: Math.max(height, parent.width * Math.max(0, Math.min(100, root.percent)) / 100)
                radius: height / 2
                color: root.low ? Theme.danger : (root.charging || root.full ? Theme.success : Theme.accent)
                Behavior on width {
                    NumberAnimation {
                        duration: Theme.motion * 3
                        easing.type: Easing.OutCubic
                    }
                }
            }
            Rectangle {
                visible: root.limitOn && root.limitEnd > 0 && root.limitEnd < 100
                x: parent.width * root.limitEnd / 100 - 1
                anchors.verticalCenter: parent.verticalCenter
                width: 2
                height: 12
                radius: width / 2
                color: Qt.alpha(Theme.text, 0.45)
            }
        }

        // ADR 0296: the battery at a glance, four readings
        // in one row of equal tiles under the charge bar:
        // what it draws or takes now, what it holds when full, what the last
        // 24 hours used on battery, and how much of its first capacity it
        // still holds. A reading the machine does not give is left out.
        Row {
            id: glance
            Layout.fillWidth: true
            Layout.topMargin: 16
            visible: root.has && cells.count > 0
            spacing: 8
            readonly property var items: [
                root.watts > 0.05 ? ["zap", Battery.wattsWords(root.watts), root.charging ? "Charging" : "Drawing"] : null,
                root.pack && root.pack.energyCapacity > 0 ? ["battery", Battery.whWords(root.pack.energyCapacity), "Size"] : null,
                root.anyPast ? ["history", Battery.usedOnBattery(Battery.historyPoints(root.rows, root.readAt - 24 * 3600, root.readAt)) + "%", "Used 24 h"] : null,
                root.pack && root.pack.healthSupported && root.pack.healthPercentage > 0 ? ["heart", Math.round(root.pack.healthPercentage) + "%", "Health"] : null
            ].filter(x => x !== null)
            Repeater {
                id: cells
                model: glance.items
                // Saman (2026-12-24): the readings in one row, each its own
                // tile of the same width, a gap like the buttons' between
                // them: a small icon, the value, a quiet word, centred.
                Rectangle {
                    required property var modelData
                    width: (glance.width - glance.spacing * (glance.items.length - 1)) / glance.items.length
                    height: 76
                    radius: Theme.radiusSmall
                    color: Qt.alpha(Theme.raised, 0.55)
                    border.width: 1
                    border.color: Qt.alpha(Theme.border, 0.7)
                    Column {
                        anchors.centerIn: parent
                        spacing: 3
                        Icon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            name: modelData[0]
                            size: 15
                            color: Theme.muted
                        }
                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: modelData[1]
                            font.pixelSize: Math.round(15 * Appearance.textScale)
                            font.weight: Font.DemiBold
                            font.features: {
                                "tnum": 1
                            }
                            color: Theme.text
                        }
                        Label {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: modelData[2]
                            small: true
                            color: Theme.muted
                        }
                    }
                }
            }
        }

        // ADR 0292: a hairline sets the history apart from the answer.
        Hairline {
            Layout.topMargin: 16
            visible: root.has && root.anyPast
        }

        // ADR 0292: over the curve, the range in quiet words and the range
        // switch; while the curve is pointed at, the exact reading there:
        // when, the percent, and whether it was on power.
        Item {
            id: pastHead
            Layout.fillWidth: true
            Layout.topMargin: 12
            visible: root.has && root.anyPast
            implicitHeight: range.implicitHeight
            readonly property var at: past.at >= 0 ? past.pts[past.at] : null
            // #346 review: right to left, the switch and the words trade
            // places, as the curve does.
            LayoutMirroring.enabled: past.rtl
            LayoutMirroring.childrenInherit: true
            Row {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: pastHead.at ? Battery.whenWords(pastHead.at.t, root.nowS) : Battery.rangeWords(root.hours, past.pts.length < 2)
                    small: true
                    strong: pastHead.at !== null
                    color: pastHead.at ? Theme.text : Theme.muted
                    font.features: {
                        "tnum": 1
                    }
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: pastHead.at !== null
                    text: pastHead.at ? Math.round(pastHead.at.y * 100) + "%" : ""
                    small: true
                    strong: true
                    color: pastHead.at && pastHead.at.charging ? Theme.success : Theme.accent
                    font.features: {
                        "tnum": 1
                    }
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: pastHead.at !== null && pastHead.at.charging
                    text: "On power"
                    small: true
                    color: Theme.muted
                }
            }
            Segmented {
                id: range
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: 96
                implicitHeight: 28
                label: "History range"
                options: Battery.rangeOptions()
                current: String(root.hours)
                onChosen: id => root.hours = Number(id)
            }
        }

        // ADR 0292 (builds on ADR 0286): the charge as one smooth curve
        // through UPower's own readings, ending at now: on battery in the
        // accent, on power in green with a small bolt, each over a soft
        // wash that fades to nothing; faint lines at 25, 50 and 75 %; the
        // hours under it. Pointed at (mouse, drag, or the arrow keys), a
        // fine line and a dot mark the nearest reading and the line above
        // says it exactly. Before UPower has a history, one slim bar.
        Item {
            id: past
            Layout.fillWidth: true
            Layout.topMargin: pastHead.visible ? 10 : 16
            visible: root.has
            readonly property var pts: Battery.withNow(root.history, root.percent, root.charging || root.plugged, root.readAt > 0 ? Math.max(root.readAt, Math.floor(root.now / 1000)) : Math.floor(root.now / 1000))
            // The reading pointed at, or -1.
            property int at: -1
            // #346 review: in a right-to-left session (SIMURVAN_RTL=1) time
            // runs from right to left: now at the left edge, and the curve,
            // the hours, the pointer and the keys all follow.
            readonly property bool rtl: Ui.rightToLeft
            implicitHeight: pts.length > 1 ? 124 : 4
            activeFocusOnTab: pts.length > 1
            Accessible.role: Accessible.Graphic
            Accessible.focusable: true
            Accessible.name: "Battery history, last " + root.hours + " hours"
            Accessible.description: past.at >= 0 ? Battery.readingLine(past.pts[past.at], root.nowS) : "Battery " + root.percent + " percent now. Use the arrow keys to read the charge at any time."
            onPtsChanged: if (at >= pts.length)
                at = pts.length - 1
            onActiveFocusChanged: at = activeFocus ? pts.length - 1 : (area.containsMouse ? at : -1)
            function pointAt(px) {
                const a = Battery.plotArea(width, height - 18, 8);
                at = Battery.nearest(pts, Battery.shareAt(px, width, a.w, rtl));
            }
            // Left and Right walk the readings one by one (mirrored right
            // to left, ADR 0255); Home and End jump to the first and now;
            // Escape lets go.
            Keys.onPressed: event => {
                const n = pts.length, back = event.key === (past.rtl ? Qt.Key_Right : Qt.Key_Left), fwd = event.key === (past.rtl ? Qt.Key_Left : Qt.Key_Right);
                if (n < 2)
                    return;
                const i = at < 0 ? n - 1 : at;
                if (back || event.key === Qt.Key_H)
                    at = Math.max(0, i - 1);
                else if (fwd || event.key === Qt.Key_L)
                    at = Math.min(n - 1, i + 1);
                else if (event.key === Qt.Key_Home)
                    at = 0;
                else if (event.key === Qt.Key_End)
                    at = n - 1;
                else if (event.key === Qt.Key_Escape && at >= 0)
                    at = -1;
                else
                    return;
                event.accepted = true;
            }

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
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: parent.height - 18
                visible: past.pts.length > 1
                antialiasing: true
                property var pts: past.pts
                property int at: past.at
                property bool rtl: past.rtl
                onRtlChanged: requestPaint()
                property bool limit: root.limitOn
                property color line: root.low ? Theme.danger : Theme.accent
                property color power: Theme.success
                onPtsChanged: requestPaint()
                onAtChanged: requestPaint()
                onLimitChanged: requestPaint()
                onWidthChanged: requestPaint()
                onHeightChanged: requestPaint()
                onLineChanged: requestPaint()
                // A new range fades in; nothing moves with reduced motion.
                Connections {
                    target: root
                    function onHoursChanged() {
                        if (!Theme.reducedMotion) {
                            graph.opacity = 0;
                            fadeIn.restart();
                        }
                    }
                }
                NumberAnimation {
                    id: fadeIn
                    target: graph
                    property: "opacity"
                    to: 1
                    duration: Theme.motionSlow
                    easing.type: Easing.OutCubic
                }
                onPaint: {
                    const c = getContext("2d");
                    c.reset();
                    const p = pts;
                    if (!p || p.length < 2)
                        return;
                    // Right to left, the whole drawing is mirrored: now
                    // and its room at the left (Battery.pixelAt is the same
                    // map for the hours and the pointer).
                    if (rtl) {
                        c.translate(width, 0);
                        c.scale(-1, 1);
                    }
                    // Room for the dot's halo at the right, the top and the
                    // bottom, so it is whole at 100% and at 0%.
                    const r = 8, a = Battery.plotArea(width, height, r), w = a.w, top = a.top;
                    const X = x => x * w, Y = y => top + (1 - y) * (a.bottom - top);
                    // ADR 0292: faint lines at 25, 50 and 75 %, under all.
                    c.lineWidth = 1;
                    c.strokeStyle = Qt.alpha(Theme.muted, Theme.dark ? 0.42 : 0.4);
                    c.setLineDash([1, 3]);
                    for (const q of [0.25, 0.5, 0.75]) {
                        // The charge limit's own line stands alone.
                        if (limit && Math.abs(q - root.limitEnd / 100) < 0.06)
                            continue;
                        const gy = Math.round(Y(q)) + 0.5;
                        c.beginPath();
                        c.moveTo(0, gy);
                        c.lineTo(w, gy);
                        c.stroke();
                    }
                    c.setLineDash([]);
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
                    // ADR 0292: a small bolt on each stretch on power, just
                    // above the line (under it when the line is near the top).
                    for (const bx of Battery.boltSpots(spans, 32 / Math.max(1, w))) {
                        const cy = Y(Battery.curveY(segs, bx)), up = cy - 9 >= 6;
                        c.save();
                        c.translate(X(bx) - 4.5, up ? cy - 17 : cy + 6);
                        c.scale(0.45, 0.45);
                        c.beginPath();
                        c.moveTo(13, 2);
                        c.lineTo(3, 14);
                        c.lineTo(12, 14);
                        c.lineTo(11, 22);
                        c.lineTo(21, 10);
                        c.lineTo(12, 10);
                        c.closePath();
                        c.fillStyle = power;
                        c.fill();
                        c.restore();
                    }
                    const dot = (dx, dy, col) => {
                        c.beginPath();
                        c.arc(dx, dy, 7.5, 0, Math.PI * 2);
                        c.fillStyle = Qt.alpha(col, 0.18);
                        c.fill();
                        c.beginPath();
                        c.arc(dx, dy, 4.5, 0, Math.PI * 2);
                        c.fillStyle = Theme.surface;
                        c.fill();
                        c.beginPath();
                        c.arc(dx, dy, 3, 0, Math.PI * 2);
                        c.fillStyle = col;
                        c.fill();
                    };
                    // Now: a dot in a soft halo, ringed by the panel's colour.
                    const e = p[p.length - 1], ex = X(e.x), ey = Y(e.y);
                    // The dot takes the colour the curve ends in: both read
                    // the last point (on power while charging or plugged in).
                    const now = e.charging ? power : line;
                    // ADR 0292: the reading pointed at: a fine line down
                    // to the hours and a dot on the curve; now quiets.
                    if (at >= 0 && at < p.length) {
                        const q = p[at], qx = Math.round(X(q.x)) + 0.5, qc = q.charging ? power : line;
                        c.strokeStyle = Qt.alpha(Theme.text, 0.28);
                        c.lineWidth = 1;
                        c.beginPath();
                        c.moveTo(qx, 0);
                        c.lineTo(qx, height);
                        c.stroke();
                        if (at !== p.length - 1) {
                            c.beginPath();
                            c.arc(ex, ey, 3, 0, Math.PI * 2);
                            c.fillStyle = Qt.alpha(now, 0.55);
                            c.fill();
                        }
                        dot(X(q.x), Y(q.y), qc);
                    } else
                        dot(ex, ey, now);
                }
            }
            // The hours under the curve, and "Now" at its end.
            Item {
                id: hoursRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: 14
                visible: past.pts.length > 1
                readonly property real w: Battery.plotArea(width, graph.height, 8).w
                Repeater {
                    model: past.pts.length > 1 ? Battery.hourTicks(root.readAt - root.hours * 3600, root.readAt, root.hours) : []
                    Label {
                        required property var modelData
                        x: Math.round(Battery.pixelAt(modelData.x, hoursRow.width, hoursRow.w, past.rtl) - width / 2)
                        anchors.bottom: parent.bottom
                        text: modelData.label
                        font.pixelSize: Math.round(10 * Appearance.textScale)
                        font.features: {
                            "tnum": 1
                        }
                        color: Theme.muted
                    }
                }
                Label {
                    x: past.rtl ? 0 : parent.width - width
                    anchors.bottom: parent.bottom
                    text: "Now"
                    font.pixelSize: Math.round(10 * Appearance.textScale)
                    color: Theme.subtext
                }
            }
            MouseArea {
                id: area
                anchors.fill: graph
                enabled: past.pts.length > 1
                hoverEnabled: true
                preventStealing: true
                cursorShape: Qt.CrossCursor
                onPositionChanged: mouse => past.pointAt(mouse.x)
                onPressed: mouse => past.pointAt(mouse.x)
                onExited: if (!past.activeFocus)
                    past.at = -1
            }
        }

        // ADR 0290: a hairline between the panel's parts.
        Hairline {
            Layout.topMargin: 14
            visible: root.has || Status.powerProfile !== null
        }
        // Power mode: a few short choices, Left and Right.
        Segmented {
            apart: true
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
            apart: true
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
