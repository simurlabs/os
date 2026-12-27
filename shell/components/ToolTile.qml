import QtQuick
import qs.services

// One tool of a panel as a square tile (ADR 0211): its icon, its name and
// what it holds now, and its key in the corner once the keyboard is in
// use. It answers like every row (Feel, ADR 0200), and its edge takes the
// accent while what it opened is open. Enter or a click uses it.
FocusScope {
    id: root
    property string icon: ""
    property string title: ""
    property string value: ""
    property color valueColor: Theme.text
    property string key: ""
    property bool busy: false
    property bool open: false
    // ADR 0297: a button in a row, its icon and one word on one line:
    // what it holds now when it holds something, else its name.
    property bool compact: false
    readonly property bool selected: activeFocus
    // ADR 0346: one light. The keys' tile and the pointer's wear the same
    // glass over the well and the same 1px glass edge.
    readonly property bool lit: (selected && Ui.keysShown) || (hover.hovered && !Ui.keysShown)
    signal activated
    implicitHeight: compact ? 42 : 66
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: title + ", " + value
    Accessible.onPressAction: root.activated()

    Keys.onPressed: event => {
        Ui.key(event);
        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.activated();
            event.accepted = true;
        }
    }

    // ADR 0246: a soft raised tile, as the menu's live tiles; the one
    // whose view is open wears a thin accent ring.
    Rectangle {
        anchors.fill: parent
        radius: Theme.radiusInner
        // ADR 0289: a quiet well with a hairline, as the panels' pills;
        // the one whose view is open takes the accent.
        color: root.open ? Qt.alpha(Theme.accent, 0.12) : root.lit && tap.pressed ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassPressed) : root.lit ? Qt.tint(Qt.alpha(Theme.raised, 0.75), Theme.glassHover) : Qt.alpha(Theme.raised, 0.75)
        border.color: root.open ? Theme.accent : root.lit ? Theme.glassEdge : Qt.alpha(Theme.border, 0.9)
        border.width: 1
        scale: tap.pressed ? 0.97 : 1
        transformOrigin: Item.Center
        Behavior on color {
            ColorAnimation {
                duration: Theme.motion
            }
        }
    }
    HoverHandler {
        id: hover
    }
    Row {
        id: compactRow
        visible: root.compact
        anchors.centerIn: parent
        spacing: 7
        Icon {
            id: compactIcon
            anchors.verticalCenter: parent.verticalCenter
            name: root.icon
            size: 16
            color: root.open ? Theme.accent : Theme.subtext
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            // What it holds now says more than its name, when it holds one.
            text: root.value !== "" ? root.value : root.title
            // #352 review: the row stays inside its button at any text size
            // (8 px each side, the 16 px icon and the 7 px gap), shortened
            // with an ellipsis; read from the button, never from the row it
            // sizes, so the row stays centred.
            width: Math.min(implicitWidth, root.width - 16 - 16 - 7)
            elide: Text.ElideRight
            strong: true
            font.features: {
                "tnum": 1
            }
            color: root.value !== "" && root.valueColor !== Theme.text ? root.valueColor : Theme.text
        }
    }
    Icon {
        id: ico
        visible: !root.compact
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: 10
        name: root.icon
        size: 16
        color: root.open ? Theme.accent : Theme.subtext
    }
    Text {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 9
        visible: Ui.keysShown && root.key !== "" && !root.compact
        text: root.key
        font.family: Theme.font
        font.features: {
            "tnum": 1
        }
        font.pixelSize: 10
        color: root.selected ? Theme.accent : Theme.muted
    }
    Label {
        id: name
        visible: !root.compact
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: val.top
        anchors.leftMargin: 10
        anchors.rightMargin: 8
        text: root.title
        small: true
        color: Theme.muted
    }
    Label {
        id: val
        visible: !root.compact
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: 10
        anchors.rightMargin: 8
        anchors.bottomMargin: 9
        text: root.value
        small: true
        strong: true
        font.features: {
            "tnum": 1
        }
        color: root.valueColor
    }
    // Working: the same running line every row uses.
    Rectangle {
        id: run
        visible: root.busy
        anchors.bottom: parent.bottom
        width: parent.width / 3
        height: 2
        color: Theme.accent
        NumberAnimation on x {
            running: root.busy && !Theme.reducedMotion
            loops: Animation.Infinite
            from: -run.width
            to: root.width
            duration: 900
        }
    }
    MouseArea {
        id: tap
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: {
            root.forceActiveFocus();
            root.activated();
        }
    }
}
