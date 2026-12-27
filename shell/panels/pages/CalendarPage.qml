import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Calendar (ADR 0187, 0206, 0216), quiet, minimal and a large square: the panel is as
// tall as it is wide. One line first: the chosen day's number large, its
// weekday and month beside it (the Solar Hijri date under them when the
// bar shows it), how far it is from today and the time on the right. Then
// the month as bare numbers in square tiles: no borders, other months'
// days faint, always six weeks, today a square of accent, the chosen day a
// quiet fill (ADR 0200). Arrows
// move the chosen day (Left and Right a day, Up and Down a week), and
// crossing a month's edge turns the month; Page Up and Page Down turn a
// month, T comes back to today. The month slides the way it
// turns; nothing moves with reduced motion. Opened by the bar's clock or
// SUPER+CTRL+C.
FocusScope {
    id: root
    property Item first: grid
    // The panel is a large square (ADR 0216): 820 px, or as much as the
    // screen's height leaves above the bar. The card adds 16 px of margin
    // on each side, so the page is as tall as it is wide.
    readonly property int largest: 820
    readonly property int preferredWidth: Math.max(560, Math.min(largest, Screen.height > 0 ? Screen.height - 120 : largest))
    // A sheet keeps its own size (ADR 0274).
    readonly property bool sheet: true
    // The words around the month grow with the square, so the header and
    // the weekdays keep the same weight beside the days (ADR 0216).
    readonly property real k: preferredWidth / 600
    implicitHeight: preferredWidth - 36

    readonly property date today: new Date(Clock.now.getFullYear(), Clock.now.getMonth(), Clock.now.getDate())
    // The chosen day; the month shown is the one it falls in.
    property date chosen: today
    readonly property date month: new Date(chosen.getFullYear(), chosen.getMonth(), 1)
    property int turn: 0      // -1 or 1: the way the month last turned, for the slide

    function same(a, b) {
        return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate();
    }
    function choose(d) {
        const was = root.month;
        root.chosen = d;
        if (d.getFullYear() !== was.getFullYear() || d.getMonth() !== was.getMonth()) {
            root.turn = d > was ? 1 : -1;
            slide.restart();
        }
    }
    function byDays(n) {
        choose(new Date(chosen.getFullYear(), chosen.getMonth(), chosen.getDate() + n));
    }
    function byMonths(n) {
        // The same day of the other month, or its last day.
        const last = new Date(chosen.getFullYear(), chosen.getMonth() + n + 1, 0).getDate();
        choose(new Date(chosen.getFullYear(), chosen.getMonth() + n, Math.min(chosen.getDate(), last)));
    }

    // The week starts on Saturday where the Persian date is on (ADR 0138),
    // else on Monday.
    readonly property bool persian: Layers.bar.date === "jalali"
    readonly property int weekStart: persian ? 6 : 1
    readonly property var dayNames: {
        const en = ["S", "M", "T", "W", "T", "F", "S"];
        return Array.from({
            length: 7
        }, (_, i) => en[(weekStart + i) % 7]);
    }
    // Always six weeks from the start of the month's first, so the month
    // is the same square every time and the panel never jumps.
    readonly property var days: {
        const first = root.month;
        const back = (first.getDay() - weekStart + 7) % 7;
        const weeks = 6;
        const start = new Date(first.getFullYear(), first.getMonth(), 1 - back);
        return Array.from({
            length: weeks * 7
        }, (_, i) => new Date(start.getFullYear(), start.getMonth(), start.getDate() + i));
    }
    function fa(d) {
        const j = Clock.toJalali(d.getFullYear(), d.getMonth() + 1, d.getDate());
        return Clock.weekdaysFa[d.getDay()] + " " + Clock.digitsFa(j[2]) + " " + Clock.monthsFa[j[1] - 1] + " " + Clock.digitsFa(j[0]);
    }
    // How far the chosen day is from today, in words.
    readonly property string distance: {
        const n = Math.round((chosen - today) / 86400000);
        if (n === 0)
            return "Today";
        if (n === 1)
            return "Tomorrow";
        if (n === -1)
            return "Yesterday";
        const a = Math.abs(n);
        const words = a < 14 ? a + " days" : a < 60 ? Math.round(a / 7) + " weeks" : Math.round(a / 30.44) + " months";
        return n > 0 ? "In " + words : words + " ago";
    }
    readonly property bool away: !same(chosen, today)

    Keys.onPressed: event => {
        Ui.key(event, true);
        const k = event.key;
        if (k === Qt.Key_Left || k === Qt.Key_H)
            byDays(-1);
        else if (k === Qt.Key_Right || k === Qt.Key_L)
            byDays(1);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            byDays(-7);
        else if (k === Qt.Key_Down || k === Qt.Key_J)
            byDays(7);
        else if (k === Qt.Key_PageUp || k === Qt.Key_BracketLeft)
            byMonths(-1);
        else if (k === Qt.Key_PageDown || k === Qt.Key_BracketRight)
            byMonths(1);
        else if (k === Qt.Key_T || k === Qt.Key_Home)
            choose(today);
        else
            return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        anchors.fill: parent
        spacing: 0

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 12
            title: "Calendar"
            onBack: Ui.back()
        }

        // One line first: the chosen day, large, and how far it is.
        Item {
            Layout.fillWidth: true
            implicitHeight: Math.max(big.implicitHeight, words.implicitHeight)
            Text {
                id: big
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: Math.round(96 * root.k * Appearance.textScale)
                text: root.chosen.getDate()
                font.family: Theme.font
                font.features: { "tnum": 1 }
                font.pixelSize: Math.round(72 * root.k * Appearance.textScale)
                font.weight: Font.Light
                color: Theme.text
            }
            Column {
                id: words
                anchors.left: big.right
                anchors.leftMargin: 8
                anchors.right: side.left
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Label {
                    width: parent.width
                    text: root.chosen.toLocaleDateString(Qt.locale("en_US"), "dddd")
                    font.pixelSize: Math.round(20 * root.k * Appearance.textScale)
                    font.weight: Font.DemiBold
                }
                Label {
                    width: parent.width
                    text: root.chosen.toLocaleDateString(Qt.locale("en_US"), "MMMM yyyy")
                    font.pixelSize: Math.round(15 * root.k * Appearance.textScale)
                    color: Theme.subtext
                }
                Label {
                    width: parent.width
                    visible: root.persian
                    text: root.fa(root.chosen)
                    horizontalAlignment: Text.AlignLeft
                    font.family: Theme.fontFa
                    font.pixelSize: Math.round(13 * root.k * Appearance.textScale)
                    color: Theme.muted
                }
            }
            Column {
                id: side
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6
                Row {
                    anchors.right: parent.right
                    spacing: 4
                    IconButton {
                        name: "chevron-left"
                        label: "Previous month"
                        size: Math.round(16 * root.k)
                        onClicked: root.byMonths(-1)
                    }
                    IconButton {
                        name: "chevron-right"
                        label: "Next month"
                        size: Math.round(16 * root.k)
                        onClicked: root.byMonths(1)
                    }
                }
                Label {
                    anchors.right: parent.right
                    text: root.distance
                    font.pixelSize: Math.round(14 * root.k * Appearance.textScale)
                    color: root.away ? Theme.accent : Theme.subtext
                }
                Label {
                    anchors.right: parent.right
                    text: Clock.time
                    font.pixelSize: Math.round(12 * root.k * Appearance.textScale)
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    color: Theme.muted
                }
            }
        }

        // The weekdays, then the month: bare numbers in square tiles. The
        // grid takes the height the square leaves.
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.topMargin: 12
            Grid {
                id: grid
                anchors.fill: parent
                columns: 7
                focus: true
                activeFocusOnTab: true
                readonly property real cellW: Math.floor(width / 7)
                readonly property real cellH: Math.floor((height - head) / 6)
                readonly property real head: Math.round(28 * root.k)
                readonly property real tile: Math.max(24, Math.min(cellW, cellH) - 8)
                Accessible.role: Accessible.Table
                Accessible.name: root.chosen.toLocaleDateString(Qt.locale("en_US"), "dddd d MMMM yyyy")

                // The month slides in from the way it turned.
                transform: Translate {
                    id: shiftX
                }
                SequentialAnimation {
                    id: slide
                    PropertyAction {
                        target: grid
                        property: "opacity"
                        value: Theme.reducedMotion ? 1 : 0.2
                    }
                    PropertyAction {
                        target: shiftX
                        property: "x"
                        value: Theme.reducedMotion ? 0 : 14 * root.turn
                    }
                    ParallelAnimation {
                        NumberAnimation {
                            target: grid
                            property: "opacity"
                            to: 1
                            duration: Theme.motion * 1.4
                            easing.type: Easing.OutCubic
                        }
                        NumberAnimation {
                            target: shiftX
                            property: "x"
                            to: 0
                            duration: Theme.motion * 1.4
                            easing.type: Easing.OutCubic
                        }
                    }
                }

                Repeater {
                    model: root.dayNames
                    Item {
                        required property string modelData
                        required property int index
                        width: grid.cellW
                        height: grid.head
                        Label {
                            anchors.centerIn: parent
                            text: parent.modelData
                            font.pixelSize: Math.round(12 * root.k * Appearance.textScale)
                            font.weight: Font.DemiBold
                            // Friday, the day off, in red where the Persian date is on.
                            color: root.persian && parent.index === 6 ? Theme.danger : Theme.muted
                        }
                    }
                }
                Repeater {
                    model: root.days
                    Item {
                        id: day
                        required property var modelData
                        readonly property bool inMonth: modelData.getMonth() === root.month.getMonth()
                        readonly property bool isToday: root.same(modelData, root.today)
                        readonly property bool isChosen: root.same(modelData, root.chosen)
                        readonly property var j: Clock.toJalali(modelData.getFullYear(), modelData.getMonth() + 1, modelData.getDate())
                        width: grid.cellW
                        height: grid.cellH
                        // Every day of the month is a tile (ADR 0216), softly
                        // rounded inside the square panel (ADR 0246). Today:
                        // a tile of accent. Chosen: a stronger fill.
                        Rectangle {
                            anchors.centerIn: parent
                            width: grid.tile
                            height: grid.tile
                            radius: Theme.radiusSmall
                            visible: day.inMonth
                            color: day.isToday ? Theme.accent : day.isChosen ? Theme.raised : (dayMouse.containsMouse && !Ui.keysShown) ? Qt.tint(Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.32), Theme.glassHover) : Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.32)
                            Behavior on color {
                                ColorAnimation {
                                    duration: Theme.motion
                                }
                            }
                        }
                        // Other months' days stay, faint, so the month is a whole square.
                        Text {
                            anchors.centerIn: parent
                            anchors.verticalCenterOffset: root.persian ? -8 : 0
                            text: day.modelData.getDate()
                            font.family: Theme.font
                            font.features: { "tnum": 1 }
                            font.pixelSize: Math.round(24 * Appearance.textScale)
                            font.weight: day.isToday || day.isChosen ? Font.DemiBold : Font.Normal
                            color: day.isToday ? Theme.accentInk : !day.inMonth ? Theme.border : root.persian && day.modelData.getDay() === 5 ? Theme.danger : day.isChosen ? Theme.text : Theme.subtext
                        }
                        // The Solar Hijri day, small, under it, when the bar shows it.
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.verticalCenterOffset: 18
                            visible: root.persian
                            text: Clock.digitsFa(day.j[2])
                            font.family: Theme.fontFa
                            font.pixelSize: 13
                            color: day.isToday ? Theme.accentInk : day.inMonth ? Theme.muted : Theme.border
                        }
                        MouseArea {
                            id: dayMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.choose(day.modelData);
                                grid.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 8
            hints: root.away ? [["←→↑↓", "Day"], ["PgUp PgDn", "Month"], ["T", "Today"], ["Esc", "Close"]] : [["←→↑↓", "Day"], ["PgUp PgDn", "Month"], ["Esc", "Close"]]
        }
    }
}
