import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The panel above the bar: one page per part (ADR 0187).
// It takes the keyboard while open. Up/Down (or J/K, Tab) move, Space
// toggles, Enter opens or connects, Esc goes back, then closes.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.page !== "" && onThisScreen

    visible: open
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "simurvan-panel"
    WlrLayershell.layer: WlrLayer.Overlay
    // Constant on purpose: the window is unmapped while closed, so it only
    // holds the keyboard while open. Switching the mode on a surface that
    // is being mapped is not reliably honored by compositors.
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    // Click outside the card closes.
    MouseArea {
        anchors.fill: parent
        onClicked: Ui.close()
    }

    Card {
        id: card
        frame: true
        // The panels section (ADR 0028 layers).
        // ADR 0187: over the bar's cell that opens it, square to the bar,
        // never off the screen; the keys panel (no cell) in the middle.
        readonly property int barHeight: Layers.bar.height || 34
        readonly property real anchorX: Ui.anchorFor(Ui.page, win.modelData ? win.modelData.name : "")
        width: page.item && page.item.preferredWidth ? page.item.preferredWidth : (Layers.panels.width || 400)
        height: Math.min(page.item ? page.item.implicitHeight + 32 : 200, win.height - barHeight - 48)
        x: {
            const w = win.width;
            const want = anchorX < 0 ? (w - width) / 2 : anchorX - width / 2;
            return Math.round(Math.max(8, Math.min(want, w - width - 8)));
        }
        // Square to the bar, on whichever edge it sits (ADR 0191).
        y: Ui.barOnTop ? barHeight + 8 : parent.height - height - barHeight - 8
        clip: true

        // Swallow clicks so they do not close the panel.
        MouseArea { anchors.fill: parent }

        FocusScope {
            id: scope
            anchors.fill: parent
            anchors.margins: 16
            focus: true

            function move(forward) {
                const cur = scope.Window.activeFocusItem;
                const next = cur ? cur.nextItemInFocusChain(forward) : null;
                if (next && scope.isAncestorOf(next)) next.forceActiveFocus();
            }
            function isAncestorOf(item) {
                for (let p = item; p; p = p.parent) if (p === scope) return true;
                return false;
            }

            Keys.onPressed: event => {
                const k = event.key;
                Ui.keysShown = true;
                if (k === Qt.Key_Escape) Ui.back();
                else if (k === Qt.Key_Down || k === Qt.Key_J) move(true);
                else if (k === Qt.Key_Up || k === Qt.Key_K) move(false);
                else return;
                event.accepted = true;
            }

            Loader {
                id: page
                anchors.left: parent.left
                anchors.right: parent.right
                focus: true
                source: win.open ? Qt.resolvedUrl("pages/" + Ui.page.charAt(0).toUpperCase() + Ui.page.slice(1) + "Page.qml") : ""
                onLoaded: Qt.callLater(() => {
                    if (item && item.first) item.first.forceActiveFocus();
                })
            }
        }

        opacity: win.open ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }
    }
}
