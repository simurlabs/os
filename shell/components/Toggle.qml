import QtQuick
import qs.services

// An on/off switch. Space or Enter flips it. `label` names it for a
// screen reader (audit UI-6): what it turns on and off.
Rectangle {
    id: root
    property bool on: false
    property string label: ""
    // False where the keys stay elsewhere (a control in the menu's search
    // results, ADR 0306): a click flips it without taking focus, and Tab
    // passes it by.
    property bool takesFocus: true
    signal toggled

    Accessible.role: Accessible.CheckBox
    Accessible.name: label
    Accessible.checkable: true
    Accessible.checked: on
    Accessible.focusable: takesFocus
    Accessible.onPressAction: root.toggled()
    Accessible.onToggleAction: root.toggled()

    // ADR 0246: a pill with a round knob, the shell's one switch.
    implicitWidth: 42
    implicitHeight: 24
    radius: height / 2
    color: on ? Theme.accent : Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, Theme.dark ? 0.16 : 0.14)
    Behavior on color {
        ColorAnimation {
            duration: Theme.motionFast
        }
    }
    activeFocusOnTab: takesFocus

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.toggled(); event.accepted = true;
        }
    }
    Rectangle {
        width: 18
        height: 18
        radius: height / 2
        y: 3
        x: root.on ? root.width - width - 3 : 3
        color: root.on ? Theme.accentInk : Theme.text
        // The knob slides on the render thread (ADR 0245).
        Behavior on x {
            XAnimator {
                duration: Theme.motionFast
                easing.type: Theme.curve
            }
        }
    }
    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            if (root.takesFocus)
                root.forceActiveFocus();
            root.toggled();
        }
    }
    FocusRing {}
}
