import QtQuick
import QtQuick.Window

// The bar's end icons (BarIconsSheet.qml) in a window, grabbed on the
// first frame for tests/shell_bar_icons_test.sh (ADR 0284).
Window {
    id: win
    width: sheet.width
    height: sheet.height
    visible: true
    color: "#1A1D24"
    property bool grabbed: false
    BarIconsSheet {
        id: sheet
    }
    onFrameSwapped: {
        if (grabbed)
            return;
        grabbed = true;
        console.log("bar-icons count " + sheet.count);
        contentItem.grabToImage(function (r) {
            r.saveToFile(Qt.resolvedUrl("bar-icons.png").toString().replace("file://", ""));
            Qt.quit();
        });
    }
}
