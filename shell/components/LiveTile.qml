import QtQuick
import qs.services

// A live tile (ADR 0245, flat since ADR 0372): something of the system
// you can read at a glance and change in one step: its icon bare (accent
// while on), a name, and under them a large value (Connected, 62%,
// Sunset) or a control (`content`). At rest only a hairline draws it;
// lit, the one glass of ADR 0346 (the keys' on the chosen tile, the
// pointer's under it, never both). The last known value shows at once;
// it changes when the system answers. A press dips it in the same frame.
// Wide tiles hold a slider.
Rectangle {
    id: root
    property string icon: ""
    property string title: ""
    property string value: ""
    property bool on: true
    property bool selected: false
    // The keyboard's ring: on the chosen tile while the keys are on the
    // tiles (ADR 0255); chosen without them, a tone lifted as under the
    // pointer.
    property bool ring: selected
    default property alias content: slot.data
    signal picked
    signal pointed
    readonly property bool lit: root.selected && (Ui.keysShown || hover.hovered)

    implicitWidth: 172
    implicitHeight: 112
    radius: Theme.radiusInner
    // ADR 0346: the keys' light is the pointer's glass, no ring drawn.
    color: root.lit ? Theme.cursorFill : "transparent"
    border.width: 1
    border.color: root.lit ? Theme.cursorEdge : Theme.border
    scale: press.pressed ? 0.97 : 1
    Behavior on color {
        ColorAnimation {
            duration: Theme.motionFast
        }
    }
    Accessible.role: Accessible.Button
    Accessible.name: root.title + (root.value !== "" ? ", " + root.value : "")
    Accessible.onPressAction: root.picked()

    HoverHandler {
        id: hover
        cursorShape: Qt.PointingHandCursor
    }
    // ADR 0372: a real pointer move over it makes it the chosen one, also
    // a move inside it after the keys chose another; a tile sliding under
    // a still pointer is not chosen.
    Connections {
        target: Ui
        enabled: hover.hovered
        function onRealMove() {
            if (!Ui.keysShown)
                root.pointed();
        }
    }
    TapHandler {
        id: press
        onTapped: root.picked()
    }

    Icon {
        id: dot
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.leftMargin: 16
        anchors.topMargin: 18
        name: root.icon
        size: 22
        weight: 2
        color: root.on ? Theme.accent : Theme.muted
    }
    Label {
        anchors.left: dot.right
        anchors.leftMargin: 10
        anchors.right: parent.right
        anchors.rightMargin: 14
        anchors.verticalCenter: dot.verticalCenter
        text: root.title
        horizontalAlignment: Text.AlignLeft
        font.pixelSize: Math.round(14 * Appearance.textScale)
        font.weight: Font.Medium
        color: Theme.subtext
    }
    Label {
        visible: slot.children.length === 0
        anchors.left: parent.left
        anchors.leftMargin: 16
        anchors.right: parent.right
        anchors.rightMargin: 14
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 16
        text: root.value
        horizontalAlignment: Text.AlignLeft
        font.pixelSize: Math.round(19 * Appearance.textScale)
        font.weight: Font.Medium
        font.features: {
            "tnum": 1
        }
        color: root.on ? Theme.text : Theme.subtext
    }
    Item {
        id: slot
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.bottomMargin: 14
        height: 30
    }
}
