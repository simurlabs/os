import QtQuick
import qs.services

// A plain panel row (ADR 0200, 0201): its icon, its name, one quiet word,
// and its value on the right. It answers like every row (Feel): a fill when
// chosen, a running line while `busy`, red while `armed`, and `say()` puts
// what just happened in place of the value for a moment: "Kept" is a green
// tick alone, the word still read out (ADR 0344). `tick` is a row's state:
// a check beside its value while it is on.
// Enter or Space runs `activated`.
FocusScope {
    id: root
    property string icon: ""
    property string title: ""
    property string detail: ""      // one quiet word after the name
    // Words for a screen reader only, never drawn (ADR 0389: no
    // description on screen, the context still spoken).
    property string spoken: ""
    property string value: ""       // on the right
    property color valueColor: selected ? Theme.accent : Theme.subtext
    property bool busy: false
    property bool armed: false
    property bool tick: false
    readonly property bool selected: activeFocus
    // A row that steps through choices with Left and Right (ADR 0203):
    // small arrows round the value while chosen, dimmed at either end.
    property bool steps: false
    property bool atStart: false
    property bool atEnd: false
    signal activated
    signal stepped(int by)

    implicitHeight: 40
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: title
    Accessible.description: root.said !== "" ? root.said : [spoken, detail, value].filter(s => s !== "").join(", ")
    Accessible.focusable: true
    Accessible.onPressAction: root.activated()

    property string said: ""
    // A kept change is a tick, no word.
    readonly property bool kept: said === "Kept"
    function say(text) {
        root.said = text;
        sayTimer.restart();
    }
    Timer {
        id: sayTimer
        interval: 1800
        onTriggered: root.said = ""
    }

    Keys.onPressed: event => {
        Ui.key(event, true);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.activated();
            event.accepted = true;
        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right || (root.steps && (event.key === Qt.Key_H || event.key === Qt.Key_L))) {
            // Steps, or nothing to move sideways; the keyboard stays (ADR 0200).
            const by = (event.key === Qt.Key_Left || event.key === Qt.Key_H) ? -1 : 1;
            if (root.steps && !(by < 0 ? root.atStart : root.atEnd))
                root.stepped(by);
            event.accepted = true;
        }
    }

    Feel {
        selected: root.selected
        busy: root.busy
        armed: root.armed
    }

    Icon {
        id: ic
        visible: root.icon !== ""
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        name: root.icon
        size: 16
        color: root.selected ? Theme.accent : Theme.subtext
    }
    Label {
        id: name
        anchors.left: root.icon !== "" ? ic.right : parent.left
        anchors.leftMargin: root.icon !== "" ? 10 : 0
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(implicitWidth, root.width - (ic.visible ? ic.width + 10 : 0) - val.implicitWidth - (on.visible ? on.width + 6 : 0) - 16)
        text: root.title
        color: root.selected ? Theme.text : Theme.subtext
    }
    Label {
        anchors.left: name.right
        anchors.leftMargin: 8
        anchors.right: prev.visible ? prev.left : on.visible ? on.left : val.left
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        text: root.detail
        small: true
        color: Theme.muted
    }
    Label {
        id: next
        visible: root.steps && root.selected
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: "›"
        color: root.atEnd ? Theme.border : Theme.accent
    }
    Label {
        id: prev
        visible: next.visible
        anchors.right: on.visible ? on.left : val.left
        anchors.rightMargin: 8
        anchors.verticalCenter: parent.verticalCenter
        text: "‹"
        color: root.atStart ? Theme.border : Theme.accent
    }
    Label {
        id: val
        anchors.right: next.visible ? next.left : parent.right
        anchors.rightMargin: next.visible ? 8 : 0
        anchors.verticalCenter: parent.verticalCenter
        text: root.kept ? "" : root.said !== "" ? "✓ " + root.said : root.value
        small: true
        font.features: {
            "tnum": 1
        }
        color: root.said !== "" ? Theme.success : root.valueColor
    }
    // The row's state: on wears a check beside its value.
    Icon {
        id: on
        visible: root.tick && root.said === ""
        anchors.right: val.left
        anchors.rightMargin: 6
        anchors.verticalCenter: parent.verticalCenter
        name: "check"
        size: 14
        weight: 2
        color: root.valueColor
    }
    Icon {
        id: keptTick
        visible: root.kept
        anchors.right: val.right
        anchors.verticalCenter: parent.verticalCenter
        name: "check"
        size: 16
        weight: 2
        color: Theme.success
    }
    MouseArea {
        anchors.fill: parent
        onClicked: {
            root.forceActiveFocus();
            root.activated();
        }
    }
}
