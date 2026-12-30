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

    // Made once per screen and never taken off it, as the menu's (ADR
    // 0245, 0246): closed, the window is clear, sits under every window,
    // takes no pointer and no keys; opening lifts it over everything. The
    // keyboard mode changes on a surface that stays mapped, which
    // compositors honour (it was constant only while the window was
    // unmapped on every close). The page itself is still built only while
    // open.
    visible: true
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors { top: true; bottom: true; left: true; right: true }
    mask: open ? openMask : closedMask
    Region { id: closedMask }
    // Open, it takes every click but the bar's (ADR 0256): a click on
    // another cell hands the panel over to it in one click, a click on any
    // other part of the bar closes it there.
    // How far the bar reaches into the screen: its thickness and, on
    // Float, Island and Capsule, the room it stands off the edge (ADR 0377).
    readonly property int barHeight: Ui.barReach
    Region {
        id: openMask
        width: win.width
        height: win.height
        Region {
            intersection: Intersection.Subtract
            x: Ui.barEdge === "right" ? win.width - win.barHeight : 0
            y: Ui.barEdge === "bottom" ? win.height - win.barHeight : 0
            width: Ui.barVertical ? win.barHeight : win.width
            height: Ui.barVertical ? win.height : win.barHeight
        }
    }
    WlrLayershell.namespace: "simurvan-panel"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    // tests/menu_perf_test.sh: the first frame after opening.
    PerfProbe { name: "panel"; armed: win.open }

    // Click outside the card closes.
    MouseArea {
        anchors.fill: parent
        enabled: win.open
        onClicked: Ui.close()
    }

    // The reveal (ADR 0246): the card grows from 98% toward the bar and
    // fades in, on the render thread; nothing with reduced motion.
    ParallelAnimation {
        id: reveal
        OpacityAnimator { target: card; from: 0.4; to: 1; duration: Theme.motionSlow; easing.type: Theme.curve }
        ScaleAnimator { target: card; from: 0.98; to: 1; duration: Theme.motionSlow; easing.type: Theme.curve }
    }
    onOpenChanged: {
        if (!open) {
            reveal.stop();
        } else {
            // The bar of this screen marks the cell (ADR 0256), no other.
            Ui.panelScreen = win.modelData ? win.modelData.name : "";
            arrive();
        }
    }
    function arrive() {
        if (Theme.reducedMotion) {
            card.opacity = 1;
            card.scale = 1;
        } else {
            reveal.restart();
        }
    }
    // Handed over from one cell to another (ADR 0256): the card arrives
    // over its new cell as a fresh one does.
    Connections {
        target: Ui
        function onPageChanged() {
            if (win.open) win.arrive();
        }
    }

    // The shell's own surface (ADR 0245): square, no line, one soft shadow.
    Surface {
        id: card
        visible: win.open
        transformOrigin: Ui.barEdge === "top" ? Item.Top : Ui.barEdge === "left" ? Item.Left : Ui.barEdge === "right" ? Item.Right : Item.Bottom
        // The panels section (ADR 0028 layers).
        // ADR 0187: over the bar's cell that opens it, square to the bar,
        // never off the screen; the keys panel (no cell) in the middle.
        readonly property int barHeight: win.barHeight
        readonly property real anchorX: Ui.anchorFor(Ui.page, win.modelData ? win.modelData.name : "")
        // One width for every panel (ADR 0274), so moving from cell to cell
        // never makes the card jump sideways and every page reads on the
        // same column; the height follows the page up to one shared limit,
        // past which the page scrolls inside the card. Only a sheet (a page
        // with `sheet: true`: calendar, keys, about, new project) keeps its
        // own size.
        readonly property bool sheet: page.item ? page.item.sheet === true : false
        // On a bar on a side (ADR 0282) the card stands beside its cell,
        // centred on it along the bar, as it stands over it on the top or
        // the bottom.
        readonly property bool side: Ui.barVertical
        readonly property int space: side ? win.height - 48 : win.height - barHeight - 48
        width: sheet ? page.item.preferredWidth : Ui.panelWidth
        height: Math.min(page.item ? page.item.implicitHeight + 36 : 200, sheet ? space : Math.min(Ui.panelMaxHeight, space))
        x: {
            const w = win.width;
            if (side) return Ui.barEdge === "left" ? barHeight + 8 : w - width - barHeight - 8;
            const want = anchorX < 0 ? (w - width) / 2 : anchorX - width / 2;
            return Math.round(Math.max(8, Math.min(want, w - width - 8)));
        }
        // Square to the bar, on whichever edge it sits (ADR 0191).
        y: {
            if (!side) return Ui.barOnTop ? barHeight + 8 : parent.height - height - barHeight - 8;
            const h = parent.height;
            const want = anchorX < 0 ? (h - height) / 2 : anchorX - height / 2;
            return Math.round(Math.max(8, Math.min(want, h - height - 8)));
        }

        // Swallow clicks so they do not close the panel.
        MouseArea { anchors.fill: parent }

        // The page is clipped at the card's own edge, not at its padding,
        // so a focus ring drawn just outside a control stays whole; the
        // card's shadow lies outside this and is never cut.
        Item {
            id: room
            anchors.fill: parent
            clip: true
            FocusScope {
                id: scope
                anchors.fill: parent
                anchors.margins: 18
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
                    Ui.key(event, true);
                    const k = event.key;
                    Ui.keysShown = true;
                    if (k === Qt.Key_Escape) Ui.back();
                    else if (k === Qt.Key_Down || k === Qt.Key_J) move(true);
                    else if (k === Qt.Key_Up || k === Qt.Key_K) move(false);
                    else return;
                    event.accepted = true;
                }

                // ADR 0346: a real pointer move hands the light back.
                PointerWatch {}

                // The page scrolls when it is longer than the card; the
                // focused row is kept in view (reveal).
                PanelFrame {
                    id: frame
                    anchors.fill: parent
                    contentHeight: page.height

                    Loader {
                        id: page
                        width: frame.width
                        height: item ? item.implicitHeight : 0
                        focus: true
                        source: win.open ? Qt.resolvedUrl(Ui.page + "/" + Ui.page.charAt(0).toUpperCase() + Ui.page.slice(1) + "Page.qml") : ""
                        // ADR 0301: the page arrives in layers.
                        onLoaded: {
                            arrival.play(item);
                            Qt.callLater(() => {
                                frame.reset();
                                if (item && item.first) item.first.forceActiveFocus();
                            });
                        }
                    }
                    Arrival {
                        id: arrival
                    }
                }
                readonly property Item focused: scope.Window.activeFocusItem
                onFocusedChanged: frame.reveal(focused)
            }
        }
    }
}
