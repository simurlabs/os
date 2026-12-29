import QtQuick
import qs.services
import qs.components

// The Shelf (ADR 0341): the switches and the capture tools in one quiet
// row of icons, out of the bar until wanted. Its mark in the bar opens it
// under the pointer; SUPER+Comma opens it with the keyboard. The one
// pointed at, or chosen by the keys, says its name and its letter over it.
// Left and Right move (the ends meet), Enter does, a letter does at once,
// Esc closes. A tool takes the screen, so the shelf closes for it.
FocusScope {
    id: root
    signal done
    implicitWidth: card.width
    implicitHeight: card.height + tipRoom
    // Room over the row for the name of the one chosen.
    readonly property int tipRoom: 40

    // The screen it is open on: Record the screen records this one.
    property string screenName: ""

    // The items, fixed: their id, letter, icon and whether each is a
    // switch. What changes (on or off, the recording's time, a missing
    // program) is read by the functions below, so the row's icons stay the
    // same objects while a switch flips or the timer ticks.
    readonly property var defs: [
        { id: "dnd", letter: "Z", toggle: true },
        { id: "night", letter: "L", toggle: true },
        { id: "awake", letter: "E", toggle: true },
        { id: "voice", letter: "T", toggle: true, soon: true },
        { id: "area", letter: "S" },
        { id: "screen", letter: "A" },
        { id: "rec", letter: "R" },
        { id: "recall", letter: "W" },
        { id: "colour", letter: "C" }
    ]
    function there(id) {
        switch (id) {
        case "dnd":
            return Status.dnd !== null;
        case "rec":
            return Toggles.canRecord || Toggles.recording;
        case "recall":
            return Toggles.canRecord && !Toggles.recording;
        case "colour":
            return Toggles.canPick;
        default:
            return true;
        }
    }
    function isOn(id) {
        return id === "dnd" ? Status.dnd === true : id === "night" ? Status.nightLight === true : id === "awake" ? Toggles.keepAwake : false;
    }
    function isLive(id) {
        return id === "rec" && Toggles.recording;
    }
    function titleOf(id) {
        return ({
                dnd: "Do not disturb",
                night: "Night light",
                awake: "Keep awake",
                voice: "Talk to the model",
                area: "Screenshot of an area",
                screen: "Screenshot of the screen",
                rec: Toggles.recording ? "Stop recording, " + Toggles.recordTime : "Record an area",
                recall: "Record the screen",
                colour: "Pick a colour, copied"
            })[id] || "";
    }
    function iconOf(id) {
        return ({
                dnd: Status.dnd ? "bell-off" : "bell",
                night: "moon",
                awake: "coffee",
                voice: "mic",
                area: "scaling",
                screen: "monitor",
                rec: "video",
                recall: "screen-share",
                colour: "target"
            })[id] || "";
    }
    function act(id) {
        switch (id) {
        case "dnd":
            Status.setDnd(!Status.dnd);
            break;
        case "night":
            Status.setNightLight(!Status.nightLight);
            break;
        case "awake":
            Toggles.toggleKeepAwake();
            break;
        case "area":
            Toggles.screenshot(false);
            break;
        case "screen":
            Toggles.screenshot(true);
            break;
        case "rec":
            Toggles.toggleRecord("");
            break;
        case "recall":
            Toggles.toggleRecord(root.screenName);
            break;
        case "colour":
            Toggles.pickColour();
            break;
        }
    }
    readonly property var shown: root.defs.filter(d => root.there(d.id))
    // Where the switches end and the tools begin, for the hairline.
    readonly property int firstTool: root.shown.findIndex(d => !d.toggle)
    property int at: 0
    // The keys are in use: the one chosen shows its ring and its name.
    property bool keysShown: false
    property int hoverAt: -1
    // ADR 0346: one light at a time; the keys win until the pointer moves.
    readonly property int named: root.keysShown ? root.at : root.hoverAt >= 0 && root.hoverAt < root.shown.length ? root.hoverAt : -1
    property point lastPointer: Qt.point(-1, -1)
    PointerWatch {
        onMoved: p => {
            const first = root.lastPointer.x < 0;
            const still = Math.abs(p.x - root.lastPointer.x) < 1 && Math.abs(p.y - root.lastPointer.y) < 1;
            root.lastPointer = Qt.point(p.x, p.y);
            if (!first && !still)
                root.keysShown = false;
        }
    }
    readonly property var namedDef: root.named >= 0 && root.named < root.shown.length ? root.shown[root.named] : null

    onShownChanged: {
        root.at = Math.min(root.at, Math.max(0, root.shown.length - 1));
        root.hoverAt = -1;
    }

    // The middle of item i's face along the row, from its place alone.
    function faceMiddle(i) {
        return i * 44 + (root.firstTool > 0 && i >= root.firstTool ? 13 : 0) + 20;
    }

    // A tool takes the screen: the shelf leaves first, and the tool starts
    // once it is off the screen, so a capture never holds it.
    property string pending: ""
    Timer {
        id: afterClose
        interval: 220
        onTriggered: {
            const id = root.pending;
            root.pending = "";
            root.act(id);
        }
    }
    function run(i) {
        const d = root.shown[i];
        if (!d || d.soon)
            return;
        if (d.toggle || root.isLive(d.id)) {
            root.act(d.id);
            if (!d.toggle)
                root.done();
            return;
        }
        root.pending = d.id;
        root.done();
        afterClose.restart();
    }
    Keys.onPressed: event => {
        Ui.key(event);
        const n = root.shown.length;
        if (event.key === Qt.Key_Escape) {
            root.done();
            event.accepted = true;
            return;
        }
        if (n === 0)
            return;
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Right || event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
            const fwd = event.key === Qt.Key_Tab || (event.key === Qt.Key_Right) !== Ui.rightToLeft && event.key !== Qt.Key_Backtab;
            root.keysShown = true;
            root.at = (root.at + (fwd ? 1 : -1) + n) % n;
        } else if (event.key === Qt.Key_Home) {
            root.keysShown = true;
            root.at = 0;
        } else if (event.key === Qt.Key_End) {
            root.keysShown = true;
            root.at = n - 1;
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            root.run(root.at);
        } else {
            const i = root.shown.findIndex(d => d.letter === event.text.toUpperCase());
            if (i < 0)
                return;
            root.at = i;
            root.run(i);
        }
        event.accepted = true;
    }

    Surface {
        id: card
        anchors.bottom: parent.bottom
        anchors.horizontalCenter: parent.horizontalCenter
        width: row.implicitWidth + 16
        height: 56
        Row {
            id: row
            anchors.centerIn: parent
            spacing: 4
            Repeater {
                id: rep
                model: root.shown
                Item {
                    id: slot
                    required property var modelData
                    required property int index
                    readonly property bool on: root.isOn(slot.modelData.id)
                    readonly property bool live: root.isLive(slot.modelData.id)
                    readonly property bool chosen: root.keysShown && root.at === slot.index
                    readonly property bool gap: slot.index === root.firstTool && slot.index > 0
                    // faceMiddle() reads the same sizes.
                    width: 40 + (slot.gap ? 13 : 0)
                    height: 40
                    // A hairline between the switches and the tools.
                    Rectangle {
                        visible: slot.gap
                        x: 4
                        anchors.verticalCenter: parent.verticalCenter
                        width: 1
                        height: 22
                        color: Theme.border
                    }
                    Rectangle {
                        id: face
                        anchors.right: parent.right
                        width: 40
                        height: 40
                        radius: Theme.radiusInner
                        color: slot.on ? Theme.accent : slot.live ? Theme.dangerSoft : (slotMouse.containsMouse && !root.keysShown) || slot.chosen ? Qt.alpha(Theme.text, 0.09) : "transparent"
                        border.width: 0
                        border.color: slot.on ? Theme.text : Theme.accent
                        opacity: slot.modelData.soon ? 0.45 : 1
                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motionFast
                            }
                        }
                        Icon {
                            anchors.centerIn: parent
                            name: root.iconOf(slot.modelData.id)
                            size: 19
                            color: slot.on ? Theme.accentInk : slot.live ? Theme.danger : slot.chosen ? Theme.accent : Theme.subtext
                        }
                    }
                    Accessible.role: slot.modelData.toggle ? Accessible.CheckBox : Accessible.Button
                    Accessible.name: root.titleOf(slot.modelData.id)
                    Accessible.checked: slot.on
                    Accessible.onPressAction: root.run(slot.index)
                    MouseArea {
                        id: slotMouse
                        anchors.fill: face
                        hoverEnabled: true
                        cursorShape: slot.modelData.soon ? Qt.ArrowCursor : Qt.PointingHandCursor
                        onContainsMouseChanged: {
                            if (containsMouse)
                                root.hoverAt = slot.index;
                            else if (root.hoverAt === slot.index)
                                root.hoverAt = -1;
                        }
                        onClicked: {
                            root.at = slot.index;
                            root.run(slot.index);
                        }
                    }
                }
            }
        }
    }

    // ---- The name and the letter of the one pointed at or chosen, over
    // it: one bubble, moved, never one per icon. Placed by the item's index,
    // so it follows the item whatever the row redraws.
    Rectangle {
        id: tip
        visible: root.namedDef !== null
        y: 0
        x: Math.max(0, Math.min(root.width - width, card.x + row.x + root.faceMiddle(Math.max(0, root.named)) - width / 2))
        width: tipRow.implicitWidth + 20
        height: 30
        radius: Math.min(height / 2, Theme.radiusPill)
        color: Theme.raised
        border.width: 1
        border.color: Theme.border
        Row {
            id: tipRow
            anchors.centerIn: parent
            spacing: 8
            Label {
                anchors.verticalCenter: parent.verticalCenter
                readonly property var d: root.namedDef
                text: d ? root.titleOf(d.id) + (d.soon ? ", coming soon" : d.toggle ? (root.isOn(d.id) ? ", on" : ", off") : "") : ""
                small: true
                color: Theme.text
            }
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: root.namedDef ? root.namedDef.letter : ""
                small: true
                strong: true
                color: Theme.accent
            }
        }
    }
}
