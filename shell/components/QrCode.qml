import QtQuick
import qs.services

// A QR code from rows of 0 and 1 (`simurvan net qr`), drawn square and
// sharp on a light ground so any phone camera reads it, in either theme.
Rectangle {
    id: root
    property var rows: []
    property int module: 5
    readonly property int count: rows.length
    width: count * module + module * 4
    height: width
    color: "#ffffff"
    Accessible.role: Accessible.Graphic
    Accessible.name: "Code to join this network"
    Canvas {
        id: cv
        anchors.centerIn: parent
        width: root.count * root.module
        height: width
        onPaint: {
            const c = getContext("2d");
            c.reset();
            c.fillStyle = "#000000";
            for (let y = 0; y < root.count; y++) {
                const r = root.rows[y];
                for (let x = 0; x < r.length; x++) if (r[x] === "1") c.fillRect(x * root.module, y * root.module, root.module, root.module);
            }
        }
        Connections { target: root; function onRowsChanged() { cv.requestPaint(); } }
    }
}
