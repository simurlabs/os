import QtQuick
import QtQuick.Window
import "../../../shell/components" as C

// The shell's real icon components, drawn once and grabbed on their first
// frame (tests/shell_icons_draw_test.sh, ADR 0262). Nothing here changes a
// colour after the first frame: the curve renderer once drew nothing until
// a colour changed (ADR 0187), and this is how that would show.
Window {
    id: win
    width: 12 * 32
    height: 32
    visible: true
    color: "#1A1D24"
    property var names: ["monitor", "volume", "bluetooth", "battery-charging", "bell", "power", "download", "x", "wifi", "plus"]
    property bool grabbed: false

    // GraphicsInfo is read off an item in the window: the path the icons
    // themselves take.
    Item {
        id: probe
    }

    // The grab holds the items only, not the window's colour.
    Rectangle {
        anchors.fill: parent
        color: "#1A1D24"
    }

    Row {
        x: 6
        y: 6
        spacing: 12
        Repeater {
            model: win.names
            C.Icon {
                name: modelData
                size: 20
                color: "#E8E6E1"
            }
        }
        C.WifiIcon {
            level: 3
            size: 20
            color: "#E8E6E1"
        }
        C.SimurghMark {
            size: 20
            color: "#E8E6E1"
        }
    }

    onFrameSwapped: {
        if (grabbed)
            return;
        grabbed = true;
        console.log("icons-draw api " + (probe.GraphicsInfo.api === GraphicsInfo.Software ? "software" : "gpu"));
        contentItem.grabToImage(function (r) {
            r.saveToFile(Qt.resolvedUrl("drawn.png").toString().replace("file://", ""));
            Qt.quit();
        });
    }
}
