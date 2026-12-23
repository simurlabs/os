import QtQuick
import Quickshell

// The pixel ratio of the window this item is drawn in (ADR 0281): 1.25 on
// a screen scaled by 1.25, where Screen.devicePixelRatio can say 2. The
// icon components load this file by name, so they stay plain Qt Quick:
// outside Quickshell (tests/shell_icons_draw_test.sh) it does not load and
// they fall back to the screen's ratio. 0 when no window says.
Item {
    readonly property real ratio: QsWindow.window && QsWindow.window.devicePixelRatio > 0 ? QsWindow.window.devicePixelRatio : 0
}
