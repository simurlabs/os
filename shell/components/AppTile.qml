import QtQuick
import Quickshell
import Quickshell.Widgets
import qs.services

// An app as a tile (ADR 0245): its icon on a softly rounded well, its name
// under it. The chosen tile's well is lit with the accent's soft tone and
// a thin accent ring; under the pointer the well lifts a tone. `shortcut`
// is the quiet number of Alt+N, shown once the keyboard is in use.
Item {
    id: root
    property string icon: ""
    // A line icon of the shell instead of an app's own (All apps).
    property string glyph: ""
    property string title: ""
    property bool selected: false
    // The keyboard's ring: on the chosen tile while the keys are on the
    // tiles (ADR 0255); chosen without them, only its soft fill.
    property bool ring: selected
    property string shortcut: ""
    property int well: 68
    signal picked

    implicitWidth: well + 24
    implicitHeight: well + 34
    Accessible.role: Accessible.Button
    Accessible.name: root.title + (root.shortcut !== "" ? ", Alt " + root.shortcut : "")
    Accessible.onPressAction: root.picked()

    Rectangle {
        id: plate
        width: root.well
        height: root.well
        radius: Theme.rounded ? Theme.radiusInner + 4 : 0
        anchors.horizontalCenter: parent.horizontalCenter
        color: root.selected && Ui.keysShown ? Qt.tint(Theme.raised, Theme.cursorFill) : (hover.hovered && !Ui.keysShown) ? Qt.tint(Theme.raised, Theme.glassHover) : Theme.raised
        // ADR 0346: the keys' light is the pointer's glass, no ring drawn.
        border.width: 0
        scale: press.pressed ? 0.94 : 1
        Behavior on color {
            ColorAnimation {
                duration: Theme.motionFast
            }
        }
        Icon {
            anchors.centerIn: parent
            visible: root.glyph !== ""
            name: root.glyph
            size: Math.round(root.well * 0.36)
            weight: 2
            color: root.selected ? Theme.accent : Theme.subtext
        }
        IconImage {
            anchors.centerIn: parent
            visible: root.glyph === ""
            implicitSize: Math.round(root.well * 0.58)
            source: root.glyph === "" ? Quickshell.iconPath(root.icon, "application-x-executable") : ""
            asynchronous: true
        }
        Label {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: 6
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
        anchors.topMargin: 8
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width
        horizontalAlignment: Text.AlignHCenter
        text: root.title
        font.pixelSize: Math.round(13 * Appearance.textScale)
        color: root.selected ? Theme.text : Theme.subtext
    }
    HoverHandler {
        id: hover
        cursorShape: Qt.PointingHandCursor
    }
    TapHandler {
        id: press
        onTapped: root.picked()
    }
}
