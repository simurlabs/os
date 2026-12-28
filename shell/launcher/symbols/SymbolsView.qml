import QtQuick
import qs.services
import qs.components

// Symbols, the third picker beside Clipboard and Emoji (ADR 0342): the
// marks a keyboard does not show. First the ones Persian writing needs
// (the half-space, the guillemets, the Persian comma), then arrows,
// punctuation, maths and signs. Enter types the one chosen, Shift+Enter
// copies it; the line under the grid names it.
FocusScope {
    id: root
    signal back
    property real avail: 540
    implicitHeight: root.avail

    readonly property int cols: 12
    readonly property var groups: [
        {
            title: "Persian",
            items: [["\u200C", "Half-space", "ZWNJ"], ["\u00AB", "Left guillemet"], ["\u00BB", "Right guillemet"], ["\u060C", "Persian comma"], ["\u061B", "Persian semicolon"], ["\u061F", "Persian question mark"], ["\u066A", "Persian percent"], ["\u066B", "Decimal separator"], ["\u066C", "Thousands separator"], ["\uFDFC", "Rial"], ["\u0640", "Tatweel"], ["\u200F", "Right-to-left mark", "RLM"]]
        },
        {
            title: "Arrows",
            items: [["\u2190", "Left"], ["\u2192", "Right"], ["\u2191", "Up"], ["\u2193", "Down"], ["\u2194", "Left right"], ["\u21D0", "Double left"], ["\u21D2", "Double right"], ["\u21A9", "Return"], ["\u21B5", "Enter"], ["\u2197", "Up right"], ["\u2198", "Down right"], ["\u27F3", "Again"]]
        },
        {
            title: "Punctuation",
            items: [["\u2014", "Em dash"], ["\u2013", "En dash"], ["\u2026", "Ellipsis"], ["\u2022", "Bullet"], ["\u00B7", "Middle dot"], ["\u00B0", "Degree"], ["\u2032", "Prime"], ["\u2033", "Double prime"], ["\u201C", "Left quote"], ["\u201D", "Right quote"], ["\u00A7", "Section"], ["\u00B6", "Paragraph"]]
        },
        {
            title: "Maths and signs",
            items: [["\u00B1", "Plus minus"], ["\u00D7", "Times"], ["\u00F7", "Divide"], ["\u2260", "Not equal"], ["\u2248", "About"], ["\u2264", "At most"], ["\u2265", "At least"], ["\u221E", "Infinity"], ["\u2713", "Check"], ["\u2122", "Trade mark"], ["\u00A9", "Copyright"], ["\u20AC", "Euro"]]
        }
    ]
    property int g: 0
    property int i: 0
    readonly property var cur: root.groups[root.g].items[root.i]
    // Typed into the window in front, or copied.
    function pick(gi, ii, copy) {
        root.g = gi;
        root.i = ii;
        const ch = root.groups[gi].items[ii][0];
        if (copy)
            Emoji.copyText(ch);
        else
            Emoji.typeText(ch);
    }
    // The chosen row in sight on a short screen: the grid scrolls above
    // the footer, which always shows. At once and on the laid-out grid:
    // forceLayout places every row before one is read, so a reveal never
    // reads a stale place (a later turn of the event loop raced the
    // layout and left the last row hidden in CI, #402). Again when the
    // space or the grid changes, so the chosen row stays in sight.
    function reveal() {
        grid.forceLayout();
        const row = rows.itemAt(root.g);
        if (!row)
            return;
        const top = Math.max(0, Math.min(row.y, flick.contentHeight - flick.height));
        if (row.y < flick.contentY)
            flick.contentY = top;
        else if (row.y + row.height > flick.contentY + flick.height)
            flick.contentY = Math.max(0, row.y + row.height - flick.height);
    }
    onGChanged: root.reveal()

    Keys.onPressed: event => {
        Ui.key(event);
        Ui.keysShown = true;
        const n = root.groups[root.g].items.length;
        // The row is mirrored in a right-to-left menu: the arrow moves the
        // way it is drawn.
        const fwd = (event.key === Qt.Key_Right) !== Ui.rightToLeft;
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
            root.i = (root.i + (fwd ? 1 : -1) + n) % n;
        else if (event.key === Qt.Key_Up) {
            root.g = (root.g - 1 + root.groups.length) % root.groups.length;
            root.i = Math.min(root.i, root.groups[root.g].items.length - 1);
        } else if (event.key === Qt.Key_Down) {
            root.g = (root.g + 1) % root.groups.length;
            root.i = Math.min(root.i, root.groups[root.g].items.length - 1);
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.pick(root.g, root.i, !!(event.modifiers & Qt.ShiftModifier));
        } else if (event.key === Qt.Key_Escape) {
            Ui.launcherOpen = false;
        } else if (event.key === Qt.Key_Backspace) {
            // Alone, back one level is away (ADR 0342).
            root.back();
        } else if (event.key === Qt.Key_Home) {
            root.i = 0;
        } else if (event.key === Qt.Key_End) {
            root.i = root.groups[root.g].items.length - 1;
        } else
            return;
        event.accepted = true;
    }

    Flickable {
        id: flick
        objectName: "symbolsFlick"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: foot.top
        anchors.bottomMargin: 8
        contentWidth: width
        contentHeight: grid.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        onHeightChanged: root.reveal()
        onContentHeightChanged: root.reveal()
        Column {
            id: grid
            width: flick.width
            spacing: 14
            Repeater {
                id: rows
                model: root.groups
                Column {
                    id: group
                    required property var modelData
                    required property int index
                    objectName: "symbolsRow" + index
                    width: grid.width
                    spacing: 6
                    Label {
                        text: group.modelData.title
                        small: true
                        strong: true
                        color: Theme.muted
                        leftPadding: 4
                    }
                    Row {
                        spacing: 0
                        Repeater {
                            model: group.modelData.items
                            Rectangle {
                                id: cell
                                required property var modelData
                                required property int index
                                readonly property bool chosen: root.g === group.index && root.i === cell.index
                                Accessible.role: Accessible.Button
                                Accessible.name: cell.modelData[1]
                                Accessible.selected: cell.chosen
                                Accessible.onPressAction: root.pick(group.index, cell.index, false)
                                width: Math.floor(grid.width / root.cols)
                                height: 52
                                radius: Theme.radiusInner
                                color: cell.chosen && Ui.keysShown ? Theme.cursorFill : (cellMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                                border.width: (cell.chosen && Ui.keysShown) ? 1 : 0
                                border.color: Theme.cursorEdge
                                // An invisible mark is shown by its short name.
                                Text {
                                    anchors.centerIn: parent
                                    text: cell.modelData[2] ? cell.modelData[2] : cell.modelData[0]
                                    font.family: cell.modelData[2] ? Theme.font : "Vazirmatn"
                                    font.pixelSize: cell.modelData[2] ? 11 : 22
                                    font.bold: cell.modelData[2] !== undefined
                                    color: cell.chosen ? Theme.accent : Theme.text
                                }
                                MouseArea {
                                    id: cellMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pick(group.index, cell.index, false)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // ---- The one chosen, by name, and what the keys do.
    Item {
        id: foot
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 40
        Hairline {
            anchors.top: parent.top
            width: parent.width
        }
        Label {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            anchors.verticalCenterOffset: 4
            text: root.cur[1]
            strong: true
        }
    }
}
