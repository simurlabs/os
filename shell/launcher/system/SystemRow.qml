import QtQuick
import qs.services
import qs.components

// One row of System's two columns (ADR 0340): an icon, a name, the page
// it lives in when the search found it, a word on how it stands now, and
// a chevron. Chosen, it is drawn bold in the accent; lit (the keys are on
// it) it takes the pointer's own soft glass alone (ADR 0346), no line at its start (Saman).
Rectangle {
    id: row
    property string icon: ""
    property string title: ""
    property string path: ""
    property string note: ""
    property bool chevron: false
    property bool chosen: false
    property bool lit: false
    signal clicked

    height: 44
    radius: Theme.radiusSmall
    color: row.lit && Ui.keysShown ? Theme.cursorFill : (mouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : row.chosen ? Qt.alpha(Theme.text, 0.04) : "transparent"
    Behavior on color {
        ColorAnimation {
            duration: Theme.motionFast
        }
    }
    Accessible.role: Accessible.Button
    Accessible.name: (row.path !== "" ? row.path + ", " : "") + row.title + (row.note !== "" ? ", " + row.note : "")
    Accessible.selected: row.chosen
    Accessible.onPressAction: row.clicked()

    Icon {
        id: glyph
        anchors.left: parent.left
        anchors.leftMargin: 16
        anchors.verticalCenter: parent.verticalCenter
        name: row.icon
        size: 17
        color: row.chosen ? Theme.accent : Theme.subtext
    }
    Label {
        anchors.left: glyph.right
        anchors.leftMargin: 14
        anchors.right: tail.left
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        text: (row.path !== "" ? row.path + "  \u203A  " : "") + row.title
        strong: row.chosen
        color: Theme.text
        elide: Text.ElideRight
    }
    Row {
        id: tail
        anchors.right: parent.right
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        spacing: 10
        // The word never takes the name's room: at most two fifths of the
        // row, shortened (review on #400).
        Label {
            anchors.verticalCenter: parent.verticalCenter
            visible: text !== ""
            text: row.note
            small: true
            color: Theme.muted
            objectName: "rowNote"
            width: Math.min(implicitWidth, row.width * 0.4)
            elide: Text.ElideRight
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: row.chevron
            name: row.LayoutMirroring.enabled ? "chevron-left" : "chevron-right"
            size: 13
            color: row.chosen ? Theme.accent : Theme.muted
        }
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: row.clicked()
    }
}
