import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Every key, in the shell (ADR 0187): SUPER+/ opens it in the middle of the
// screen. It replaces the text file in a terminal: nobody is sent to a file
// to learn a key. Typing filters.
FocusScope {
    id: root
    property Item first: filter.input
    implicitHeight: col.implicitHeight
    readonly property int preferredWidth: 760

    readonly property string q: filter.text.trim().toLowerCase()
    function shown(entry) {
        return root.q === "" || entry[1].toLowerCase().indexOf(root.q) >= 0
            || entry[0].join(" ").toLowerCase().indexOf(root.q) >= 0;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 12

        PageHeader { Layout.fillWidth: true; title: "Keys"; onBack: Ui.back() }

        Field {
            id: filter
            Layout.fillWidth: true
            placeholder: "Find a key"
        }

        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 28
            rowSpacing: 14
            Repeater {
                model: Shortcuts.groups
                ColumnLayout {
                    id: group
                    required property var modelData
                    readonly property var rows: modelData.keys.filter(k => root.shown(k))
                    visible: rows.length > 0
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: (col.width - 28) / 2
                    spacing: 4
                    SectionTitle { Layout.fillWidth: true; text: group.modelData.title }
                    Repeater {
                        model: group.rows
                        RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: 26
                            Label { Layout.fillWidth: true; text: modelData[1]; color: Theme.text }
                            KeyChord { keys: modelData[0] }
                        }
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            hints: [["Type", "Find"], ["Esc", "Close"]]
        }
    }
}
