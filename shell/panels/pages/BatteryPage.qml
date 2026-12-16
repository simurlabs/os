import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Battery (ADR 0187): how full, how long, and the power profile. Its own
// panel, opened by the bar's battery cell or SUPER+CTRL+P.
FocusScope {
    id: root
    property Item first: Status.powerProfile !== null ? profile : null
    implicitHeight: col.implicitHeight
    readonly property var bat: Status.battery
    readonly property int percent: bat ? bat.percent : 0
    readonly property bool charging: bat !== null && bat.state === "charging"
    readonly property color level: bat && bat.low && !charging ? Theme.danger : (charging ? Theme.success : Theme.accent)

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 10

        PageHeader { Layout.fillWidth: true; title: "Battery"; onBack: Ui.back() }

        // No battery: a desktop on a cable, a virtual machine.
        Label {
            Layout.fillWidth: true
            visible: root.bat === null
            text: "This machine runs on mains power."
            color: Theme.subtext
        }

        // How full: the number, large, and ten square cells.
        RowLayout {
            Layout.fillWidth: true
            visible: root.bat !== null
            spacing: 14
            Label {
                text: root.percent
                font.family: Theme.fontMono
                font.pixelSize: 44
                font.weight: Font.DemiBold
                color: root.level
            }
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                Label { text: "%"; font.pixelSize: 16; color: Theme.muted }
                Label {
                    Layout.fillWidth: true
                    text: root.bat ? [Format.batteryState(root.bat), Format.batteryNote(root.bat)].filter(s => s !== "").join(" · ") : ""
                    color: Theme.subtext
                }
            }
        }
        Row {
            Layout.fillWidth: true
            visible: root.bat !== null
            spacing: 3
            Accessible.role: Accessible.ProgressBar
            Accessible.name: "Battery " + root.percent + " percent"
            Repeater {
                model: 10
                Rectangle {
                    required property int index
                    width: (col.width - 27) / 10
                    height: 10
                    radius: Theme.radiusControl
                    color: root.percent >= (index + 1) * 10 - 5 ? root.level : Theme.raised
                    border.color: Theme.border
                    border.width: root.percent >= (index + 1) * 10 - 5 ? 0 : Theme.borderWidth
                }
            }
        }

        SectionTitle { Layout.fillWidth: true; text: "Power profile"; visible: Status.powerProfile !== null }
        Segmented {
            id: profile
            Layout.fillWidth: true
            visible: Status.powerProfile !== null
            label: "Power profile"
            options: Format.profiles
            current: Status.powerProfile || ""
            onChosen: id => Status.setProfile(id)
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["←→", "Profile"], ["Esc", "Close"]]
        }
    }
}
