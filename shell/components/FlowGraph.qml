import QtQuick
import qs.services

// Live traffic as one picture (ADR 0211): down a soft filled wave, up a
// thin line over it, both on one scale, newest on the right; the two
// rates under it. One graph reads faster than two boxes side by side.
Item {
    id: root
    property var down: []
    property var up: []
    property string downText: ""
    property string upText: ""
    property color downColor: Theme.accent
    property color upColor: Theme.turquoise
    readonly property int points: 40
    implicitHeight: graph.height + 6 + legend.implicitHeight
    Accessible.role: Accessible.Indicator
    Accessible.name: "Down " + downText + ", up " + upText

    onDownChanged: graph.requestPaint()
    onUpChanged: graph.requestPaint()
    onWidthChanged: graph.requestPaint()

    Canvas {
        id: graph
        width: parent.width
        height: 44
        renderStrategy: Canvas.Cooperative
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const w = width, h = height, n = root.points;
            const d = root.down.slice(-n), u = root.up.slice(-n);
            // A null is a second nobody measured (ADR 0271): the line breaks
            // there rather than join across it.
            const nums = d.concat(u).filter(v => v !== null && v !== undefined);
            const peak = Math.max(1, ...nums);
            const step = w / (n - 1);
            const y = v => h - 2 - (h - 6) * v / peak;
            // the floor
            ctx.strokeStyle = Theme.border;
            ctx.lineWidth = 1;
            ctx.beginPath();
            ctx.moveTo(0, h - 0.5);
            ctx.lineTo(w, h - 0.5);
            ctx.stroke();
            // Runs of measured points, as [first index, last index].
            function runs(a) {
                const out = [];
                let start = -1;
                for (let i = 0; i <= a.length; i++) {
                    const ok = i < a.length && a[i] !== null && a[i] !== undefined;
                    if (ok && start < 0)
                        start = i;
                    if (!ok && start >= 0) {
                        if (i - 1 > start)
                            out.push([start, i - 1]);
                        start = -1;
                    }
                }
                return out;
            }
            const xd = i => w - (d.length - 1 - i) * step;
            for (const [a0, a1] of runs(d)) {
                ctx.beginPath();
                ctx.moveTo(xd(a0), h);
                for (let i = a0; i <= a1; i++)
                    ctx.lineTo(xd(i), y(d[i]));
                ctx.lineTo(xd(a1), h);
                ctx.closePath();
                ctx.fillStyle = Qt.rgba(root.downColor.r, root.downColor.g, root.downColor.b, 0.22);
                ctx.fill();
                ctx.beginPath();
                for (let i = a0; i <= a1; i++)
                    i === a0 ? ctx.moveTo(xd(i), y(d[i])) : ctx.lineTo(xd(i), y(d[i]));
                ctx.strokeStyle = root.downColor;
                ctx.lineWidth = 1.5;
                ctx.stroke();
            }
            const xu = i => w - (u.length - 1 - i) * step;
            for (const [a0, a1] of runs(u)) {
                ctx.beginPath();
                for (let i = a0; i <= a1; i++)
                    i === a0 ? ctx.moveTo(xu(i), y(u[i])) : ctx.lineTo(xu(i), y(u[i]));
                ctx.strokeStyle = root.upColor;
                ctx.lineWidth = 1.5;
                ctx.stroke();
            }
        }
    }
    Row {
        id: legend
        anchors.top: graph.bottom
        anchors.topMargin: 6
        anchors.left: parent.left
        spacing: 16
        Repeater {
            model: [["↓", root.downText, root.downColor], ["↑", root.upText, root.upColor]]
            Row {
                required property var modelData
                spacing: 6
                Rectangle {
                    width: 8
                    height: 8
                    anchors.verticalCenter: parent.verticalCenter
                    color: parent.modelData[2]
                }
                Text {
                    text: parent.modelData[0] + " " + parent.modelData[1]
                    font.family: Theme.font
                    font.features: { "tnum": 1 }
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    color: Theme.text
                }
            }
        }
    }
}
