import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Calendar (ADR 0187): the month, square cells, both calendars at once:
// the Gregorian day large, the Solar Hijri day small in each cell's corner.
// ←/→ (or H/L) change the month, T comes back to today. Opened by the
// bar's clock or SUPER+CTRL+C.
FocusScope {
    id: root
    property Item first: grid
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 380

    // The month shown: its first day.
    property date month: new Date(Clock.now.getFullYear(), Clock.now.getMonth(), 1)
    function shift(n) { root.month = new Date(root.month.getFullYear(), root.month.getMonth() + n, 1); }
    function today() { root.month = new Date(Clock.now.getFullYear(), Clock.now.getMonth(), 1); }

    // The week starts on Saturday where the Persian date is on (ADR 0138),
    // else on Monday.
    readonly property bool persian: Layers.bar.date === "jalali"
    readonly property int weekStart: persian ? 6 : 1
    readonly property var dayNames: {
        const en = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"];
        return Array.from({ length: 7 }, (_, i) => en[(weekStart + i) % 7]);
    }
    // 42 days from the start of the week the month starts in.
    readonly property var days: {
        const first = root.month;
        const back = (first.getDay() - weekStart + 7) % 7;
        const start = new Date(first.getFullYear(), first.getMonth(), 1 - back);
        return Array.from({ length: 42 }, (_, i) => new Date(start.getFullYear(), start.getMonth(), start.getDate() + i));
    }
    readonly property var jalaliRange: {
        const a = Clock.toJalali(month.getFullYear(), month.getMonth() + 1, 1);
        const last = new Date(month.getFullYear(), month.getMonth() + 1, 0);
        const b = Clock.toJalali(last.getFullYear(), last.getMonth() + 1, last.getDate());
        return a[1] === b[1] ? Clock.monthsFa[a[1] - 1] + " " + Clock.digitsFa(a[0])
            : Clock.monthsFa[a[1] - 1] + " – " + Clock.monthsFa[b[1] - 1] + " " + Clock.digitsFa(b[0]);
    }

    Keys.onPressed: event => {
        const k = event.key;
        if (k === Qt.Key_Left || k === Qt.Key_H) shift(-1);
        else if (k === Qt.Key_Right || k === Qt.Key_L) shift(1);
        else if (k === Qt.Key_T) today();
        else return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 10

        PageHeader {
            Layout.fillWidth: true
            title: root.month.toLocaleDateString(Qt.locale("en_US"), "MMMM yyyy")
            onBack: Ui.back()
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: root.jalaliRange
                font.family: Theme.fontFa
                font.pixelSize: 12
                color: Theme.muted
            }
        }

        // Today, in words, in both calendars.
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 52
            radius: Theme.radiusControl
            color: Theme.raised
            border.color: Theme.border
            border.width: Theme.borderWidth
            Rectangle { width: 3; height: parent.height; color: Theme.accent }
            Column {
                anchors.left: parent.left
                anchors.leftMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Label {
                    text: Clock.now.toLocaleDateString(Qt.locale("en_US"), "dddd d MMMM yyyy")
                    strong: true
                    font.pixelSize: 14
                }
                Label {
                    text: Clock.weekdaysFa[Clock.now.getDay()] + " " + Clock.digitsFa(Clock.jalali[2]) + " "
                        + Clock.monthsFa[Clock.jalali[1] - 1] + " " + Clock.digitsFa(Clock.jalali[0])
                    font.family: Theme.fontFa
                    font.pixelSize: 12
                    color: Theme.subtext
                }
            }
            Label {
                anchors.right: parent.right
                anchors.rightMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: Clock.time
                font.family: Theme.fontMono
                font.pixelSize: 20
                font.weight: Font.DemiBold
                color: Theme.accent
            }
        }

        // The weekdays, then the month.
        Grid {
            id: grid
            Layout.alignment: Qt.AlignHCenter
            columns: 7
            spacing: 2
            focus: true
            activeFocusOnTab: true
            readonly property real cell: Math.floor((col.width - 12) / 7)
            Accessible.role: Accessible.Table
            Accessible.name: root.month.toLocaleDateString(Qt.locale("en_US"), "MMMM yyyy")

            Repeater {
                model: root.dayNames
                Item {
                    required property string modelData
                    width: grid.cell
                    height: 24
                    Label { anchors.centerIn: parent; text: parent.modelData; small: true; color: Theme.muted }
                }
            }
            Repeater {
                model: root.days
                Rectangle {
                    id: day
                    required property var modelData
                    readonly property bool inMonth: modelData.getMonth() === root.month.getMonth()
                    readonly property bool isToday: modelData.toDateString() === Clock.now.toDateString()
                    readonly property bool friday: modelData.getDay() === 5
                    readonly property var j: Clock.toJalali(modelData.getFullYear(), modelData.getMonth() + 1, modelData.getDate())
                    width: grid.cell
                    height: grid.cell - 6
                    radius: Theme.radiusControl
                    color: isToday ? Theme.accent : (dayMouse.containsMouse ? Theme.raised : "transparent")
                    border.color: Theme.border
                    border.width: inMonth && !isToday ? Theme.borderWidth : 0
                    Text {
                        anchors.centerIn: parent
                        text: day.modelData.getDate()
                        font.family: Theme.fontMono
                        font.pixelSize: 14
                        font.weight: day.isToday ? Font.Bold : Font.Normal
                        color: day.isToday ? Theme.accentInk : (!day.inMonth ? Theme.border
                            : (root.persian && day.friday ? Theme.danger : Theme.text))
                    }
                    Text {
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 3
                        text: Clock.digitsFa(day.j[2])
                        font.family: Theme.fontFa
                        font.pixelSize: 9
                        color: day.isToday ? Theme.accentInk : (day.inMonth ? Theme.muted : Theme.border)
                    }
                    MouseArea { id: dayMouse; anchors.fill: parent; hoverEnabled: true }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 2
            hints: [["←→", "Month"], ["T", "Today"], ["Esc", "Close"]]
        }
    }
}
