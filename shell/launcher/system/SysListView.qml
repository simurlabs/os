import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "SystemLists.js" as Lists
import "../../services/MenuText.js" as MenuText

// A short list inside System (ADR 0340): Security, Updates and Fix a
// problem, each a few of the menu's own actions in one place. Up and
// Down (J, K) choose, Enter or Space does it, Backspace goes back to
// System, Esc closes the menu (ADR 0342).
FocusScope {
    id: root
    signal back
    // "security", "updates" or "fix".
    property string list: ""

    // A page of the menu (Channel, ADR 0374) opens inside the card, so
    // back from it is this list; Menu.open would close the card first and
    // lose where it came from (review on #460). Anything else is the
    // menu's action.
    function openRow(it) {
        if (it && it.id.startsWith("menu:")) {
            Ui.menuFrom = "settings";
            Ui.menuPage = it.id.slice(5);
            return;
        }
        Menu.open(it);
    }
    implicitHeight: col.implicitHeight

    readonly property var spec: Lists.lists[root.list] || {
        title: "",
        ids: []
    }
    // The actions as the menu knows them; one it does not know is left out.
    readonly property var rows: Lists.rows(root.list, Menu.items)
    property int at: 0
    // Updates names the channel followed on its Channel row (ADR 0374).
    onListChanged: {
        root.at = 0;
        if (root.list === "updates")
            Channel.refresh();
    }
    // The row the keys are on, in sight on a short screen (review on #400).
    onAtChanged: Qt.callLater(root.reveal)
    function reveal() {
        const row = rowRepeater.itemAt(root.at);
        let view = root.parent;
        while (view && view.contentY === undefined)
            view = view.parent;
        if (!row || !view)
            return;
        const p = row.mapToItem(view.contentItem, 0, 0);
        if (p.y < view.contentY)
            view.contentY = root.at === 0 ? 0 : Math.max(0, p.y - 8);
        else if (p.y + row.height > view.contentY + view.height)
            view.contentY = p.y + row.height - view.height + 8;
    }

    Keys.onPressed: event => {
        Ui.key(event, true);
        Ui.keysShown = true;
        const k = event.key;
        const n = root.rows.length;
        if ((k === Qt.Key_Down || k === Qt.Key_J) && n > 0)
            root.at = (root.at + 1) % n;
        else if ((k === Qt.Key_Up || k === Qt.Key_K) && n > 0)
            root.at = (root.at - 1 + n) % n;
        else if ((k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space) && n > 0)
            root.openRow(root.rows[root.at]);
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
                    id: rowRepeater
                    model: root.rows
                    Rectangle {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool chosen: Ui.keysShown && root.at === row.index
                        width: rowsCol.width
                        height: 50
                        radius: Theme.radiusInner
                        color: row.chosen ? Theme.cursorFill : (rowMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                        Accessible.role: Accessible.Button
                        Accessible.name: row.modelData.title
                        Accessible.onPressAction: root.openRow(row.modelData)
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
                            anchors.right: rowNote.visible ? rowNote.left : parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            text: row.modelData.title
                            strong: row.chosen
                            elide: Text.ElideRight
                        }
                        // The Channel row names the channel followed (ADR 0374).
                        Label {
                            id: rowNote
                            anchors.right: parent.right
                            anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            visible: text !== ""
                            text: row.modelData.id === "menu:channel" ? MenuText.channelName(Channel.channel) : ""
                            color: Theme.subtext
                            font.pixelSize: 13
                        }
                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.at = row.index;
                                root.openRow(row.modelData);
                            }
                        }
                    }
                }
            }
        }
    }
}
