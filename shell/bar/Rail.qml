import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.services
import qs.components

// The Project Rail on the left edge: a 6px strip that opens to 64px on
// hover. MOD+P opens the switcher, a separate surface that holds the
// keyboard: J/K or arrows move, 1-9 jump, Enter opens the project on its
// own workspace, Esc closes.
Scope {
    id: rail
    required property var modelData

    function activate(i) {
        Ui.switcher = false;
        if (i >= 0 && i < Projects.list.length) {
            Projects.openProject(Projects.list[i]);
        } else if (i === Projects.list.length) {
            // New project: open system.toml in the editor.
            Quickshell.execDetached(["foot", "-e", "sh", "-c", "simurvan config init >/dev/null 2>&1; exec ${EDITOR:-nano} \"$(simurvan config path)\""]);
        }
    }

    // The strip, and the icon column on hover.
    PanelWindow {
        id: strip
        screen: rail.modelData
        anchors.left: true
        margins.left: 4
        exclusiveZone: 0
        color: "transparent"
        implicitWidth: hover.containsMouse ? 96 : 18
        implicitHeight: Math.max(160, Projects.list.length * 50 + 90)
        WlrLayershell.namespace: "simurvan-rail"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        visible: !Ui.switcher
        // ADR 0074: the rail is on this screen (the desktop's cover waits
        // for it on every screen): once its window has swapped its first
        // frame, never when it is only made (audit UI-14).
        FirstFrame { onDrawn: Ui.handoffScreen("rail") }

        MouseArea {
            id: hover
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.NoButton
        }

        Rectangle {
            visible: !hover.containsMouse
            anchors.left: parent.left
            anchors.leftMargin: 4
            anchors.verticalCenter: parent.verticalCenter
            width: 6
            height: Math.max(48, Projects.list.length * 14 + 20)
            radius: 3
            color: Theme.border
            Rectangle {
                readonly property int i: Projects.list.findIndex(p => p.name === Projects.currentName)
                width: 6
                height: 18
                radius: 3
                color: Theme.accent
                visible: i >= 0
                y: 10 + i * 14 - 4
            }
        }

        RailList {
            visible: hover.containsMouse
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            width: 64
            withNames: false
            onPicked: i => rail.activate(i)
        }
    }

    // The switcher: names, numbers, keyboard.
    PanelWindow {
        id: switcher
        screen: rail.modelData
        visible: Ui.switcher
        anchors.left: true
        margins.left: 4
        exclusiveZone: 0
        color: "transparent"
        implicitWidth: 300
        implicitHeight: list.height + 60
        WlrLayershell.namespace: "simurvan-switcher"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

        property int selected: 0
        onVisibleChanged: {
            if (visible) {
                selected = Math.max(0, Projects.list.findIndex(p => p.name === Projects.currentName));
                keys.forceActiveFocus();
            }
        }

        Item {
            id: keys
            anchors.fill: parent
            focus: true
            Keys.onPressed: event => {
                const n = Projects.list.length + 1;   // + "Add a project"
                const k = event.key;
                if (k === Qt.Key_Escape) Ui.switcher = false;
                else if (k === Qt.Key_Down || k === Qt.Key_J || k === Qt.Key_Tab) switcher.selected = (switcher.selected + 1) % n;
                else if (k === Qt.Key_Up || k === Qt.Key_K || k === Qt.Key_Backtab) switcher.selected = (switcher.selected + n - 1) % n;
                else if (k === Qt.Key_Return || k === Qt.Key_Enter) rail.activate(switcher.selected);
                else if (k >= Qt.Key_1 && k <= Qt.Key_9) rail.activate(k - Qt.Key_1);
                else return;
                event.accepted = true;
            }
        }

        RailList {
            id: list
            anchors.left: parent.left
            anchors.leftMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            width: 260
            withNames: true
            selected: switcher.selected
            onPicked: i => rail.activate(i)
        }
    }
}
