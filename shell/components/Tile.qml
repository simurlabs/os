import QtQuick
import qs.services

// A quick-settings tile. Space toggles, Enter opens its panel.
Rectangle {
    id: root
    property string icon: ""
    property string title: ""
    property string subtitle: ""
    property bool on: false
    property bool available: true
    property Component glyph: null   // replaces `icon` when set
    signal toggled
    signal opened

    // For a screen reader (audit UI-6): its title, on or off, and what it
    // says; pressed, it toggles.
    Accessible.role: Accessible.CheckBox
    Accessible.name: title
    Accessible.description: subtitle
    Accessible.checkable: available
    Accessible.checked: on
    Accessible.focusable: true
    Accessible.onPressAction: if (available) root.toggled()
    Accessible.onToggleAction: if (available) root.toggled()

    implicitHeight: 58
    radius: Theme.radiusControl
    color: on ? Theme.accent : Theme.raised
    opacity: available ? 1 : 0.55
    activeFocusOnTab: true

    readonly property color ink: on ? Theme.accentInk : Theme.subtext

    Behavior on color { ColorAnimation { duration: Theme.motion } }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Space) { if (available) root.toggled(); event.accepted = true; }
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) { root.opened(); event.accepted = true; }
    }

    Row {
        anchors.left: parent.left
        anchors.leftMargin: 12
        anchors.right: chevron.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: 10
        Loader {
            anchors.verticalCenter: parent.verticalCenter
            sourceComponent: root.glyph ? root.glyph : plainIcon
        }
        Column {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - 30
            Label { text: root.title; strong: true; color: root.on ? Theme.accentInk : Theme.text; width: parent.width }
            Label { text: root.subtitle; small: true; color: root.on ? Theme.accentInk : Theme.muted; width: parent.width; visible: text !== "" }
        }
    }
    Component { id: plainIcon; Icon { name: root.icon; color: root.ink; size: 20 } }

    // The chevron half opens the panel; the rest toggles.
    Icon {
        id: chevron
        anchors.right: parent.right
        anchors.rightMargin: 10
        anchors.verticalCenter: parent.verticalCenter
        name: "chevron-right"
        size: 16
        color: root.ink
    }
    MouseArea {
        anchors.fill: parent
        anchors.rightMargin: 36
        cursorShape: Qt.PointingHandCursor
        onClicked: { root.forceActiveFocus(); if (root.available) root.toggled(); }
    }
    MouseArea {
        anchors.right: parent.right
        width: 36
        height: parent.height
        cursorShape: Qt.PointingHandCursor
        onClicked: root.opened()
    }
    FocusRing {}
}
