import QtQuick
import qs.services

// Icon, track and value. Left/Right (or H/L) move by 5, Home/End to the
// ends. Clicking the icon runs `iconClicked` (mute). `label` names it for
// a screen reader (audit UI-6), which hears its value as its description.
FocusScope {
    id: root
    property string icon: ""
    property string label: ""
    property real value: 0          // 0..100
    property real minimum: 0
    property bool dim: false        // muted: track drawn faint
    // What the number at the end says; a percentage unless set.
    property string valueText: Math.round(value) + "%"
    signal moved(real value)
    signal iconClicked

    implicitHeight: 36
    activeFocusOnTab: true
    Accessible.role: Accessible.Slider
    Accessible.name: label
    Accessible.description: valueText + (dim ? ", muted" : "")
    Accessible.focusable: true
    Accessible.onIncreaseAction: set(value + 5)
    Accessible.onDecreaseAction: set(value - 5)

    function set(v) {
        const c = Math.max(root.minimum, Math.min(100, Math.round(v)));
        if (c !== root.value) root.moved(c);
    }

    Keys.onPressed: event => {
        const k = event.key;
        if (k === Qt.Key_Left || k === Qt.Key_H) { set(value - 5); event.accepted = true; }
        else if (k === Qt.Key_Right || k === Qt.Key_L) { set(value + 5); event.accepted = true; }
        else if (k === Qt.Key_Home) { set(minimum); event.accepted = true; }
        else if (k === Qt.Key_End) { set(100); event.accepted = true; }
        else if (k === Qt.Key_M) { root.iconClicked(); event.accepted = true; }
    }

    Icon {
        id: ic
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        name: root.icon
        color: Theme.subtext
        MouseArea { anchors.fill: parent; anchors.margins: -6; onClicked: root.iconClicked() }
    }
    Item {
        id: track
        anchors.left: ic.right
        anchors.leftMargin: 12
        anchors.right: val.left
        anchors.rightMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        height: 20
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width
            height: 6
            radius: Theme.radiusControl
            color: Theme.raised
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width * root.value / 100
            height: 6
            radius: Theme.radiusControl
            color: root.dim ? Theme.muted : Theme.accent
        }
        Rectangle {
            id: knob
            x: parent.width * root.value / 100 - width / 2
            anchors.verticalCenter: parent.verticalCenter
            width: 16
            height: 16
            radius: Theme.radiusControl
            color: Theme.surface
            border.color: root.dim ? Theme.muted : Theme.accent
            border.width: 2
        }
        Rectangle {
            anchors.centerIn: knob
            width: 24
            height: 24
            radius: Theme.radiusControl
            color: "transparent"
            border.color: Theme.accent
            border.width: 2
            visible: root.activeFocus
        }
        MouseArea {
            anchors.fill: parent
            anchors.margins: -8
            onPressed: mouse => { root.forceActiveFocus(); root.set((mouse.x - 8) / track.width * 100); }
            onPositionChanged: mouse => { if (pressed) root.set((mouse.x - 8) / track.width * 100); }
        }
    }
    Label {
        id: val
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        width: Math.max(40, implicitWidth)
        horizontalAlignment: Text.AlignRight
        text: root.valueText
        font.features: { "tnum": 1 }
    }
}
