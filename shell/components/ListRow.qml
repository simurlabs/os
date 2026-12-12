import QtQuick
import qs.services

// A row in a panel list. Enter activates; Delete runs `removed` when set.
Rectangle {
    id: root
    property string title: ""
    property string detail: ""
    property bool current: false     // connected / in use
    property bool busy: false
    property Component leading: null
    property string trailingIcon: ""
    signal activated
    signal removed

    // For a screen reader (audit UI-6): its title and what it says beside.
    Accessible.role: Accessible.Button
    Accessible.name: title
    Accessible.description: busy ? "Connecting…" : (current && detail === "" ? "In use" : detail)
    Accessible.focusable: true
    Accessible.onPressAction: root.activated()

    implicitHeight: 44
    radius: Theme.radiusControl
    color: current ? Theme.accentSoft : (mouse.containsMouse ? Theme.raised : "transparent")
    activeFocusOnTab: true

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.activated(); event.accepted = true;
        } else if (event.key === Qt.Key_Delete) {
            root.removed(); event.accepted = true;
        }
    }

    Loader {
        id: lead
        anchors.left: parent.left
        anchors.leftMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        sourceComponent: root.leading
    }
    Label {
        anchors.left: lead.right
        anchors.leftMargin: 12
        anchors.right: right.left
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        text: root.title
        strong: root.current
        color: root.current ? Theme.accent : Theme.text
    }
    Row {
        id: right
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        spacing: 8
        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: root.busy ? "Connecting…" : root.detail
            small: true
            color: Theme.muted
            visible: text !== ""
        }
        Icon {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.trailingIcon !== ""
            name: root.trailingIcon
            size: root.trailingIcon === "check" ? 18 : 16
            color: root.current ? Theme.accent : Theme.subtext
        }
    }
    MouseArea {
        id: mouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: { root.forceActiveFocus(); root.activated(); }
    }
    FocusRing {}
}
