import QtQuick
import qs.services

// A text button. `primary` fills it with the accent.
Rectangle {
    id: root
    property string text: ""
    property string icon: ""
    property bool primary: false
    property bool danger: false
    signal clicked

    implicitHeight: 36
    implicitWidth: row.implicitWidth + 28
    radius: Theme.radiusControl
    color: primary ? Theme.accent : (danger ? Theme.dangerSoft : (mouse.containsMouse ? Theme.raised : Theme.surface))
    border.color: primary ? Theme.accent : (danger ? Theme.dangerSoft : Theme.border)
    border.width: 1
    activeFocusOnTab: true
    // For a screen reader (audit UI-6): its words, or `label` when the
    // words alone do not say what it does.
    property string label: ""
    Accessible.role: Accessible.Button
    Accessible.name: label !== "" ? label : text
    Accessible.focusable: true
    Accessible.onPressAction: root.clicked()

    readonly property color ink: primary ? Theme.accentInk : (danger ? Theme.danger : Theme.text)

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.clicked(); event.accepted = true;
        }
    }
    Row {
        id: row
        anchors.centerIn: parent
        spacing: 8
        Icon { anchors.verticalCenter: parent.verticalCenter; visible: root.icon !== ""; name: root.icon; size: 16; color: root.ink }
        Label { anchors.verticalCenter: parent.verticalCenter; text: root.text; strong: root.primary; color: root.ink }
    }
    MouseArea { id: mouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { root.forceActiveFocus(); root.clicked(); } }
    FocusRing {}
}
