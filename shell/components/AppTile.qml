import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.services

// An app as a tile (ADR 0245, bare since ADR 0372): its own icon, large
// and sharp with nothing behind it, its name under it. The tile is lit as
// a whole, flat (square, round only with Rounded corners): the pointer's
// glass under the pointer, the same glass on the chosen tile while the
// keys have the light (ADR 0346), never both. Coming onto it with the
// pointer says `pointed`, so the menu makes it the chosen one.
// `shortcut` is the quiet number of Alt+N, shown once the keys are used.
Item {
    id: root
    property string icon: ""
    // A line icon of the shell instead of an app's own (All apps).
    property string glyph: ""
    property string title: ""
    property bool selected: false
    // The keyboard's cursor: on the chosen tile while the keys are on the
    // tiles (ADR 0255).
    property bool ring: selected
    property string shortcut: ""
    // The icon's room; the icon fills most of it.
    property int well: 68
    readonly property bool hovered: hover.hovered
    signal picked
    signal pointed

    implicitWidth: well + 24
    implicitHeight: well + 34
    Accessible.role: Accessible.Button
    Accessible.name: root.title + (root.shortcut !== "" ? ", Alt " + root.shortcut : "")
    Accessible.onPressAction: root.picked()

    // One light (ADR 0346): the keys' on the chosen tile, the pointer's
    // under it, the same glass.
    readonly property bool lit: root.selected && (Ui.keysShown || hover.hovered)
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Theme.radiusInner
        color: root.lit ? Theme.cursorFill : "transparent"
        border.width: root.lit ? 1 : 0
        border.color: Theme.cursorEdge
    }

    Item {
        id: plate
        width: root.well
        height: root.well
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: 2
        scale: press.pressed ? 0.94 : 1
        Icon {
            anchors.centerIn: parent
            visible: root.glyph !== ""
            name: root.glyph
            size: Math.round(root.well * 0.46)
            weight: 2
            color: root.lit ? Theme.text : Theme.subtext
        }
        // An app's own icon, drawn at its size from the theme (SVG where
        // the theme has one), whole pixels so it stays sharp.
        IconImage {
            anchors.centerIn: parent
            visible: root.glyph === ""
            implicitSize: Math.round(root.well * 0.78)
            source: root.glyph === "" ? Quickshell.iconPath(root.icon, "application-x-executable") : ""
            asynchronous: true
        }
        Label {
            anchors.top: parent.top
            anchors.right: parent.right
            visible: root.shortcut !== "" && Ui.keysShown
            text: root.shortcut
            font.pixelSize: 10
            font.features: {
                "tnum": 1
            }
            color: Theme.muted
        }
    }
    Label {
        anchors.top: plate.bottom
        anchors.topMargin: 6
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - 8
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        text: root.title
        font.pixelSize: Math.round(13 * Appearance.textScale)
        color: root.lit ? Theme.text : Theme.subtext
    }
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
}
