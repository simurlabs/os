import QtQuick
import qs.services

// A live tile (ADR 0245): something of the system you can read at a glance
// and change in one step: an icon in a round well, a name, and under them
// a large value (Connected, 62%, Sunset) or a control (`content`). The
// last known value shows at once; it changes when the system answers.
// The chosen tile wears a thin accent ring; a press dips it in the same
// frame. Wide tiles hold a slider.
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

    implicitWidth: 172
    implicitHeight: 112
    radius: Theme.rounded ? Theme.radiusInner + 4 : 0
    // ADR 0346: the keys' light is the pointer's glass, no ring drawn.
    color: (hover.hovered && !Ui.keysShown) || root.selected ? Qt.tint(Theme.raised, Theme.glassHover) : Theme.raised
    border.width: 0
    border.color: Theme.accent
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
    TapHandler {
        id: press
        onTapped: root.picked()
    }

    Rectangle {
        id: dot
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 14
        width: 34
        height: 34
        radius: height / 2
        color: root.on ? Theme.accentSoft : Qt.rgba(Theme.text.r, Theme.text.g, Theme.text.b, 0.06)
        Icon {
            anchors.centerIn: parent
            name: root.icon
            size: 18
            weight: 2
            color: root.on ? Theme.accent : Theme.muted
        }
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
