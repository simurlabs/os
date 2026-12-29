import QtQuick
import qs.services

// A text button. `primary` fills it with the accent.
Rectangle {
    id: root
    property string text: ""
    property string icon: ""
    property bool primary: false
    property bool danger: false
    // `pointer`: the click came from the pointer (after its own press), not
    // a key or an assistive action (ADR 0318).
    signal clicked(bool pointer)
    // The pointer went down on it: a card can tie the click to what it
    // showed then (ADR 0318).
    signal pressed

    implicitHeight: 36
    implicitWidth: row.implicitWidth + 28
    // ADR 0246: a filled, softly rounded button with no line around it,
    // a tone lighter under the pointer, dipping the moment it is pressed.
    radius: Theme.radiusSmall
    color: primary ? Theme.accent : (danger ? Theme.dangerSoft : ((mouse.containsMouse && !Ui.keysShown) ? Qt.tint(Theme.raised, mouse.pressed ? Theme.glassPressed : Theme.glassHover) : Theme.raised))
    scale: mouse.pressed ? 0.97 : 1
    activeFocusOnTab: true
    // For a screen reader (audit UI-6): its words, or `label` when the
    // words alone do not say what it does.
    property string label: ""
    Accessible.role: Accessible.Button
    Accessible.name: label !== "" ? label : text
    Accessible.focusable: true
    Accessible.onPressAction: root.clicked(false)

    readonly property color ink: primary ? Theme.accentInk : (danger ? Theme.danger : Theme.text)

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.clicked(false); event.accepted = true;
        }
    }
    FocusRing {}
    Row {
        id: row
        anchors.centerIn: parent
        spacing: 8
        Icon { anchors.verticalCenter: parent.verticalCenter; visible: root.icon !== ""; name: root.icon; size: 16; color: root.ink }
        Label { anchors.verticalCenter: parent.verticalCenter; text: root.text; strong: root.primary; color: root.ink }
    }
    MouseArea { id: mouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onPositionChanged: m => Ui.pointerMoved(mapToItem(null, m.x, m.y)); onPressed: root.pressed(); onClicked: { root.forceActiveFocus(); root.clicked(true); } }
}
