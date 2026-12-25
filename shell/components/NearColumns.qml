import QtQuick
import "../services/KeysLogic.js" as KeysLogic

// Columns of entries that scroll together and build only what is near
// the view (ADR 0315): the Keys sheet's list. `columns` holds the columns,
// each a list of entries with their place (KeysLogic.layout: `h`, `top`,
// and `action` or `title`); an entry is built from `row` or `title` once it
// comes within KeysLogic.NEAR of the view and kept after, so an open
// builds the rows in view and scrolling back builds nothing. Every entry
// keeps its height built or not, so the columns are drawn the same.
// `chosen` is the id of the action to keep in view, built or not.
// A row or title reaches its entry as `parent` (the Loader).
Flickable {
    id: flick
    property var columns: []
    property string chosen: ""
    property Component row: null
    property Component title: null
    property color barColor: "grey"
    property int gap: 28

    contentHeight: cols.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    // An entry by its column and place, for the tests.
    function entryAt(c, i) {
        const col = colRep.itemAt(c);
        return col ? col.entries.itemAt(i) : null;
    }
    function keepInView(item) {
        if (!item) return;
        const p = item.mapToItem(cols, 0, 0);
        if (p.y < contentY) contentY = p.y;
        else if (p.y + item.height > contentY + height) contentY = p.y + item.height - height;
    }
    // Where the list is, when it is longer than its place.
    Rectangle {
        parent: flick
        visible: flick.contentHeight > flick.height + 1
        anchors.right: parent.right
        width: 3
        y: flick.height * flick.contentY / flick.contentHeight
        height: flick.height * flick.height / flick.contentHeight
        color: flick.barColor
    }
    Row {
        id: cols
        width: Math.floor(flick.width - 8)
        spacing: flick.gap
        Repeater {
            id: colRep
            model: flick.columns
            Column {
                id: column
                required property var modelData
                property alias entries: rep
                width: Math.floor((cols.width - cols.spacing) / Math.max(1, flick.columns.length))
                spacing: KeysLogic.GAP
                Repeater {
                    id: rep
                    model: column.modelData
                    Loader {
                        id: entry
                        required property var modelData
                        width: column.width
                        // Its place is known before it is built.
                        height: entry.modelData.h
                        readonly property bool near: KeysLogic.near(entry.modelData, flick.contentY, flick.height)
                        property bool seen: false
                        onNearChanged: if (near) seen = true
                        active: entry.seen || entry.near
                        readonly property bool on: entry.modelData.action !== undefined && flick.chosen !== "" && entry.modelData.action.id === flick.chosen
                        // The entry, built or not, is brought into view;
                        // it is built there.
                        onOnChanged: if (on) Qt.callLater(() => flick.keepInView(entry))
                        sourceComponent: entry.modelData.action ? flick.row : flick.title
                    }
                }
            }
        }
    }
}
