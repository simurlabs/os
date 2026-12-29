import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The layout switch (ADR 0370), SUPER+Y: the five layouts in a row on the
// screen in use, the one to apply lit, a small saffron dot on the one the
// workspace has now. No title and no key hints (the menu's look); one
// light, the soft fill, never a line or a ring. It takes no keys:
// Hyprland's config owns them while it is open (Y and the arrows move the
// light, letting go of SUPER or Enter applies, Esc cancels), so the keys
// work the same while the shell restarts. A click on a layout applies it;
// a click anywhere else closes it.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property bool shown: Layouts.switching && onThisScreen
    // One light (ADR 0346): the tile under the pointer takes it while the
    // pointer moves; a key (Y, an arrow) hands it back to the switch's own.
    property string pointed: ""
    readonly property string lit: Ui.keysShown || pointed === "" ? Layouts.lit : pointed

    WlrLayershell.namespace: "simurvan-layouts"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"
    visible: shown
    onShownChanged: if (!shown) pointed = ""

    // Anywhere but a layout: close.
    MouseArea {
        anchors.fill: parent
        enabled: win.shown
        onClicked: Layouts.cancel()
    }

    Card {
        id: card
        anchors.centerIn: parent
        width: row.implicitWidth + 24
        height: row.implicitHeight + 24
        opacity: win.shown ? 1 : 0
        scale: win.shown ? 1 : 0.97
        Behavior on opacity { NumberAnimation { duration: Theme.motionFast } }
        Behavior on scale { NumberAnimation { duration: Theme.motionFast; easing.type: Easing.OutCubic } }
        Accessible.role: Accessible.List
        Accessible.name: "Layout: " + Layouts.title(win.lit)

        Row {
            id: row
            anchors.centerIn: parent
            spacing: 8
            Repeater {
                model: Layouts.names
                Item {
                    id: tile
                    required property string modelData
                    readonly property bool lit: (Ui.keysShown || win.pointed === "" ? Layouts.lit : win.pointed) === modelData
                    readonly property bool now: Layouts.switchCurrent === modelData
                    width: 104
                    height: 96
                    Accessible.role: Accessible.ListItem
                    Accessible.name: Layouts.title(modelData) + (now ? ", now" : "")
                    Accessible.selected: lit

                    // The one light: the menu's soft glass.
                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusInner
                        color: tile.lit ? Theme.cursorFill : "transparent"
                        Behavior on color { ColorAnimation { duration: Theme.motionFast } }
                    }
                    Icon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 18
                        name: Layouts.glyph(tile.modelData)
                        size: 34
                        weight: 1.5
                        color: tile.lit ? Theme.text : Theme.subtext
                    }
                    Label {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 14
                        text: Layouts.title(tile.modelData)
                        strong: tile.lit
                        color: tile.lit ? Theme.text : Theme.subtext
                    }
                    // The layout the workspace has now: a small saffron dot.
                    Rectangle {
                        id: dot
                        visible: tile.now
                        width: 6
                        height: 6
                        radius: Theme.radiusPill
                        color: Theme.accent
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: 10
                    }
                    HoverHandler {
                        id: hover
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        cursorShape: Qt.PointingHandCursor
                        // A real pointer move takes the light from the keys;
                        // then what letting go of SUPER applies is what is
                        // lit. A still pointer under the switch as it opens
                        // never takes the keys' choice.
                        onPointChanged: {
                            if (!hovered)
                                return;
                            Ui.pointerMoved(hover.point.scenePosition);
                            if (!Ui.keysShown && Layouts.lit !== tile.modelData)
                                Layouts.light(tile.modelData);
                        }
                        onHoveredChanged: {
                            if (hovered) {
                                win.pointed = tile.modelData;
                            }
                            else if (win.pointed === tile.modelData)
                                win.pointed = "";
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: Layouts.choose(tile.modelData)
                    }
                }
            }
        }
    }
}
