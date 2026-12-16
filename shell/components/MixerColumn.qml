import QtQuick
import qs.services

// One channel of the sound mixer (ADR 0198): its level on top, a column of
// square steps of 5 percent, and its name. Up and Down (K and J) move by 5,
// Shift by 1, 1 to 9 jump to 10 to 90 percent and 0 to 100, M mutes. With
// `max` 150 the steps above the 100 line are louder than the source and
// drawn in the warning colour. Clicking a step
// sets it; the icon mutes.
FocusScope {
    id: root
    property string title: ""
    property string icon: "volume"
    property real value: 0          // 0..max
    property int max: 100
    property bool muted: false
    property bool selected: activeFocus
    signal moved(real value)
    signal muteToggled

    readonly property int steps: max / 5
    readonly property int lit: muted ? 0 : Math.round(value / 5)
    readonly property real stepHeight: (150 - (steps - 1) * 2) / steps
    implicitWidth: 76
    implicitHeight: 242
    activeFocusOnTab: true
    Accessible.role: Accessible.Slider
    Accessible.name: title
    Accessible.description: Math.round(value) + "%" + (muted ? ", muted" : "")
    Accessible.focusable: true
    Accessible.onIncreaseAction: set(value + 5)
    Accessible.onDecreaseAction: set(value - 5)

    function set(v) {
        const c = Math.max(0, Math.min(root.max, Math.round(v)));
        if (c !== Math.round(root.value)) root.moved(c);
    }

    Keys.onPressed: event => {
        const k = event.key;
        const step = (event.modifiers & Qt.ShiftModifier) ? 1 : 5;
        if (k === Qt.Key_Up || k === Qt.Key_K) { set(value + step); event.accepted = true; }
        else if (k === Qt.Key_Down || k === Qt.Key_J) { set(value - step); event.accepted = true; }
        else if (k >= Qt.Key_1 && k <= Qt.Key_9) { set((k - Qt.Key_0) * 10); event.accepted = true; }
        else if (k === Qt.Key_0) { set(100); event.accepted = true; }
        else if (k === Qt.Key_M) { root.muteToggled(); event.accepted = true; }
    }

    Rectangle {
        anchors.fill: parent
        color: root.selected ? Theme.raised : "transparent"
        border.color: root.selected ? Theme.accent : Theme.border
        border.width: Theme.borderWidth
        radius: Theme.radiusControl
    }
    Text {
        id: pct
        anchors.top: parent.top
        anchors.topMargin: 10
        anchors.horizontalCenter: parent.horizontalCenter
        text: root.muted ? "MUTE" : Math.round(root.value) + "%"
        font.family: Theme.fontMono
        font.pixelSize: root.muted ? 11 : 14
        font.weight: Font.Medium
        color: root.muted ? Theme.danger : (root.selected ? Theme.accent : Theme.text)
    }
    Column {
        id: meter
        anchors.top: pct.bottom
        anchors.topMargin: 8
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: 2
        Repeater {
            model: root.steps
            Rectangle {
                required property int index
                readonly property int level: root.steps - index
                readonly property bool loud: level > 20
                width: 28
                height: root.stepHeight
                color: level <= root.lit ? (loud ? Theme.warning : root.selected ? Theme.accent : Theme.text) : Theme.border
                opacity: level <= root.lit ? 1 : 0.6
                // The 100 percent line.
                Rectangle {
                    visible: parent.level === 20 && root.max > 100
                    anchors.bottom: parent.top
                    anchors.bottomMargin: 0
                    x: -5
                    width: 38
                    height: 1
                    color: Theme.muted
                }
                MouseArea {
                    anchors.fill: parent
                    anchors.topMargin: -1
                    anchors.bottomMargin: -1
                    onClicked: { root.forceActiveFocus(); root.set(parent.level * 5); }
                }
            }
        }
    }
    Icon {
        id: ic
        anchors.top: meter.bottom
        anchors.topMargin: 10
        anchors.horizontalCenter: parent.horizontalCenter
        name: root.muted ? "volume-x" : root.icon
        size: 16
        color: root.muted ? Theme.danger : Theme.subtext
        MouseArea { anchors.fill: parent; anchors.margins: -6; onClicked: { root.forceActiveFocus(); root.muteToggled(); } }
    }
    Text {
        anchors.top: ic.bottom
        anchors.topMargin: 6
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 4
        anchors.rightMargin: 4
        horizontalAlignment: Text.AlignHCenter
        text: root.title
        elide: Text.ElideRight
        font.family: Theme.font
        font.pixelSize: 11
        color: root.selected ? Theme.text : Theme.subtext
    }
}
