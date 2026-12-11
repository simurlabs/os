import QtQuick
import QtQuick.Window

// Says drawn() once: when the window this item is in has swapped its first
// frame, so what the window holds is on the screen, not only made (ADR
// 0074; audit UI-14: the island and the rail were counted when their
// windows were created, before either had drawn). Put it in the window's
// content; it takes no room and draws nothing.
Item {
    id: root
    signal drawn()
    property bool seen: false
    width: 0
    height: 0
    Connections {
        target: root.seen ? null : root.Window.window
        ignoreUnknownSignals: true
        function onFrameSwapped() {
            if (root.seen)
                return;
            root.seen = true;
            root.drawn();
        }
    }
}
