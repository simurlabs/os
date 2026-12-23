import QtQuick
import Quickshell
import qs.services

// The name of a bar cell and its key, said above it after a moment's hover
// (ADR 0190): what a cell does is never a guess. Square, like the rest.
// Once one tip has shown, the next cell's shows at once (Ui.tipWarm, ADR
// 0256), so running the pointer along the bar reads it without waiting.
PopupWindow {
    id: root
    property Item target: null
    property bool hovered: false
    property string text: ""
    // The cell's key (from Shortcuts), shown beside its name.
    property var keys: []

    anchor.item: target
    // Toward the desktop, wherever the bar sits (ADR 0282).
    anchor.edges: Ui.barInward
    anchor.gravity: Ui.barInward
    anchor.margins.top: Ui.barGapY(6)
    anchor.margins.left: Ui.barGapX(6)
    implicitWidth: row.implicitWidth + 20
    // Tall enough for the keycaps (ADR 0229).
    implicitHeight: 34
    color: "transparent"
    visible: shown && text !== ""
    property bool shown: false

    Timer { id: wait; interval: 550; onTriggered: root.shown = true }
    onHoveredChanged: {
        wait.stop();
        if (hovered && Ui.tipWarm) shown = true;
        else if (hovered) wait.restart();
        else shown = false;
    }
    onShownChanged: {
        if (!shown) Ui.tipHidden();
        else if (text !== "") Ui.tipShown();
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.raised
        border.color: Theme.border
        border.width: Theme.borderWidth
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 8
            Label { anchors.verticalCenter: parent.verticalCenter; text: root.text; small: true; color: Theme.text }
            KeyChord { anchors.verticalCenter: parent.verticalCenter; visible: root.keys.length > 0; keys: root.keys }
        }
    }
}
