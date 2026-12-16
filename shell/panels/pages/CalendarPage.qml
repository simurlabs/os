import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Calendar (ADR 0187, 0206), quiet and minimal. Today first: the day's
// number large, its weekday and month beside it, the time on the right,
// and the Solar Hijri date under it when the bar shows it. Then the month
// as bare numbers: no cell borders, the days of other months left out,
// today a square of accent, the chosen day a quiet fill (ADR 0200). Arrows
// move the chosen day (Left and Right a day, Up and Down a week), and
// crossing a month's edge turns the month; Page Up and Page Down turn a
// month, T comes back to today. One line under the month says the chosen
// day in words and how far it is from today. The month slides the way it
// turns; nothing moves with reduced motion. Opened by the bar's clock or
// SUPER+CTRL+C.
FocusScope {
    id: root
    property Item first: grid
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 540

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
    readonly property var jalaliRange: {
        const a = Clock.toJalali(month.getFullYear(), month.getMonth() + 1, 1);
        const last = new Date(month.getFullYear(), month.getMonth() + 1, 0);
        const b = Clock.toJalali(last.getFullYear(), last.getMonth() + 1, last.getDate());
        return a[1] === b[1] ? Clock.monthsFa[a[1] - 1] + " " + Clock.digitsFa(a[0]) : Clock.monthsFa[a[1] - 1] + " – " + Clock.monthsFa[b[1] - 1] + " " + Clock.digitsFa(b[0]);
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
        width: parent.width
        spacing: 0

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 14
            title: "Calendar"
            onBack: Ui.back()
        }

        // Today first: the number large, the words beside it.
        Item {
            Layout.fillWidth: true
            implicitHeight: Math.max(big.implicitHeight, words.implicitHeight)
            Text {
                id: big
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: root.today.getDate()
                font.family: Theme.fontMono
                font.pixelSize: Math.round(56 * Appearance.textScale)
                font.weight: Font.Light
                color: Theme.text
            }
            Column {
                id: words
                anchors.left: big.right
                anchors.leftMargin: 14
                anchors.right: clock.left
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Label {
                    width: parent.width
                    text: root.today.toLocaleDateString(Qt.locale("en_US"), "dddd")
                    font.pixelSize: Math.round(16 * Appearance.textScale)
                    font.weight: Font.DemiBold
                }
                Label {
                    width: parent.width
                    text: root.today.toLocaleDateString(Qt.locale("en_US"), "MMMM yyyy")
                    color: Theme.subtext
                }
                Label {
                    width: parent.width
                    visible: root.persian
                    text: root.fa(root.today)
                    horizontalAlignment: Text.AlignLeft
                    font.family: Theme.fontFa
                    small: true
                    color: Theme.muted
                }
            }
            Label {
                id: clock
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: 6
                text: Clock.time
                font.family: Theme.fontMono
                color: Theme.muted
            }
        }

        // The month shown, quietly, with the way to turn it.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 22
            Layout.bottomMargin: 10
            implicitHeight: monthName.implicitHeight
            Label {
                id: monthName
                anchors.left: parent.left
                text: root.month.toLocaleDateString(Qt.locale("en_US"), "MMMM yyyy").toUpperCase()
                small: true
                font.letterSpacing: 1.2
                font.weight: Font.DemiBold
                color: Theme.subtext
            }
            Label {
                anchors.left: monthName.right
                anchors.leftMargin: 10
                anchors.baseline: monthName.baseline
                visible: root.persian
                text: root.jalaliRange
                font.family: Theme.fontFa
                small: true
                color: Theme.muted
            }
            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 4
                IconButton {
                    name: "chevron-left"
                    label: "Previous month"
                    onClicked: root.byMonths(-1)
                }
                IconButton {
                    name: "chevron-right"
                    label: "Next month"
                    onClicked: root.byMonths(1)
                }
            }
        }

        // The weekdays, then the month: bare numbers.
        Grid {
            id: grid
            Layout.fillWidth: true
            columns: 7
            focus: true
            activeFocusOnTab: true
            readonly property real cell: Math.floor(col.width / 7)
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
                    width: grid.cell
                    height: 32
                    Label {
                        anchors.centerIn: parent
                        text: parent.modelData
                        small: true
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
                    width: grid.cell
                    height: grid.cell
                    // Today: a square of accent. Chosen: a quiet fill.
                    Rectangle {
                        anchors.centerIn: parent
                        width: grid.cell - 6
                        height: grid.cell - 6
                        visible: day.inMonth
                        color: day.isToday ? Theme.accent : day.isChosen ? Theme.raised : dayMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motion
                            }
                        }
                    }
                    Text {
                        anchors.centerIn: parent
                        anchors.verticalCenterOffset: root.persian ? -6 : 0
                        // Other months' days stay, faint, so the month is a whole square.
                        text: day.modelData.getDate()
                        font.family: Theme.fontMono
                        font.pixelSize: Math.round(19 * Appearance.textScale)
                        font.weight: day.isToday || day.isChosen ? Font.DemiBold : Font.Normal
                        color: day.isToday ? Theme.accentInk : !day.inMonth ? Theme.border : root.persian && day.modelData.getDay() === 5 ? Theme.danger : day.isChosen ? Theme.text : Theme.subtext
                    }
                    // The Solar Hijri day, small, under it, when the bar shows it.
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.verticalCenterOffset: 14
                        visible: root.persian
                        text: Clock.digitsFa(day.j[2])
                        font.family: Theme.fontFa
                        font.pixelSize: 11
                        color: day.isToday ? Theme.accentInk : day.inMonth ? Theme.muted : Theme.border
                    }
                    MouseArea {
                        id: dayMouse
                        anchors.fill: parent
                        enabled: true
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

        // The chosen day in words, and how far it is.
        Item {
            Layout.fillWidth: true
            Layout.topMargin: 12
            implicitHeight: chosenLine.implicitHeight + (chosenFa.visible ? chosenFa.implicitHeight + 2 : 0)
            Label {
                id: chosenLine
                anchors.left: parent.left
                anchors.right: far.left
                anchors.rightMargin: 8
                text: root.chosen.toLocaleDateString(Qt.locale("en_US"), "dddd d MMMM")
                color: root.away ? Theme.text : Theme.subtext
            }
            Label {
                id: far
                anchors.right: parent.right
                anchors.baseline: chosenLine.baseline
                text: root.distance
                small: true
                color: root.away ? Theme.accent : Theme.muted
            }
            Label {
                id: chosenFa
                anchors.top: chosenLine.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                visible: root.persian
                text: root.fa(root.chosen)
                font.family: Theme.fontFa
                small: true
                color: Theme.muted
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 14
            hints: root.away ? [["←→↑↓", "Day"], ["PgUp PgDn", "Month"], ["T", "Today"], ["Esc", "Close"]] : [["←→↑↓", "Day"], ["PgUp PgDn", "Month"], ["Esc", "Close"]]
        }
    }
}
