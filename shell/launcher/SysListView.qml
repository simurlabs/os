import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// A short list inside System (ADR 0340): Security, Updates and Fix a
// problem, each a few of the menu's own actions in one place. Up and
// Down (J, K) choose, Enter or Space does it, Backspace goes back to
// System, Esc closes the menu (ADR 0342).
FocusScope {
    id: root
    signal back
    // "security", "updates" or "fix".
    property string list: ""
    implicitHeight: col.implicitHeight

    readonly property var lists: ({
            security: {
                title: "Security",
                ids: ["sys:password", "shell:fingerprint"]
            },
            updates: {
                title: "Updates",
                ids: ["panel:updates", "shell:earlier", "panel:firmware", "sys:time-sync"]
            },
            fix: {
                title: "Fix a problem",
                ids: ["sys:wifi-restart", "sys:bluetooth-restart", "sys:sound-restart", "sys:shell-restart", "sys:doctor"]
            }
        })
    readonly property var spec: root.lists[root.list] || {
        title: "",
        ids: []
    }
    // The actions as the menu knows them; one it does not know is left out.
    readonly property var rows: root.spec.ids.map(id => Menu.items.find(it => it.id === id)).filter(it => it !== undefined)
    property int at: 0
    onListChanged: root.at = 0

    Keys.onPressed: event => {
        Ui.keysShown = true;
        const k = event.key;
        const n = root.rows.length;
        if ((k === Qt.Key_Down || k === Qt.Key_J) && n > 0)
            root.at = (root.at + 1) % n;
        else if ((k === Qt.Key_Up || k === Qt.Key_K) && n > 0)
            root.at = (root.at - 1 + n) % n;
        else if ((k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) && n > 0)
            Menu.open(root.rows[root.at]);
        else if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Backspace)
            root.back();
        else
            return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 14
        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton {
                name: Ui.rightToLeft ? "chevron-right" : "chevron-left"
                size: 18
                label: "Back to System"
                onClicked: root.back()
            }
            Label {
                text: root.spec.title
                font.pixelSize: 16
                strong: true
            }
        }
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: rowsCol.implicitHeight
            radius: Theme.radiusInner
            color: Qt.alpha(Theme.raised, 0.45)
            Column {
                id: rowsCol
                width: parent.width
                Repeater {
                    model: root.rows
                    Rectangle {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool chosen: Ui.keysShown && root.at === row.index
                        width: rowsCol.width
                        height: 50
                        radius: Theme.radiusInner
                        color: row.chosen ? Theme.accentSoft : rowMouse.containsMouse ? Qt.alpha(Theme.text, 0.05) : "transparent"
                        Accessible.role: Accessible.Button
                        Accessible.name: row.modelData.title
                        Accessible.onPressAction: Menu.open(row.modelData)
                        Icon {
                            id: rowIcon
                            anchors.left: parent.left
                            anchors.leftMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            name: row.modelData.icon
                            size: 17
                            color: row.chosen ? Theme.accent : Theme.subtext
                        }
                        Label {
                            anchors.left: rowIcon.right
                            anchors.leftMargin: 12
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            text: row.modelData.title
                            strong: row.chosen
                            elide: Text.ElideRight
                        }
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.at = row.index;
                                Menu.open(row.modelData);
                            }
                        }
                    }
                }
            }
        }
        KeyHints {
            Layout.fillWidth: true
            hints: [["↑↓", "Choose"], ["Enter", "Do it"], ["Backspace", "Back"], ["Esc", "Close"]]
        }
    }
}
