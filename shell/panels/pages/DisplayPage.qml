import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Display: brightness and night light.
FocusScope {
    id: root
    property Item first: Status.brightness !== null ? bright : night
    implicitHeight: col.implicitHeight

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Display"; onBack: Ui.back() }

        SectionTitle { Layout.fillWidth: true; text: "Brightness"; visible: Status.brightness !== null }
        SliderRow {
            id: bright
            Layout.fillWidth: true
            visible: Status.brightness !== null
            label: "Brightness"
            icon: "sun"
            minimum: 5
            value: Status.brightness || 0
            onMoved: v => Status.setBrightness(v)
        }
        Label {
            Layout.fillWidth: true
            visible: Status.brightness === null
            text: "This screen's brightness is set on the monitor itself."
            color: Theme.muted
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }

        SectionTitle { Layout.fillWidth: true; text: "Night light" }
        RowLayout {
            Layout.fillWidth: true
            spacing: 12
            Icon { name: "moon"; color: Theme.subtext }
            Column {
                Layout.fillWidth: true
                Label { text: "Warm colors"; strong: true }
                Label { text: "Easier on the eyes after dark (4500 K)"; small: true; color: Theme.muted }
            }
            Toggle { id: night; label: "Night light"; on: Status.nightLight; onToggled: Status.setNightLight(!on) }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["←→", "Brightness"], ["Space", "Night light"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
