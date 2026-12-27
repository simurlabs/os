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

    // Each item: id, title, icon, letter, whether it is there and on, and
    // what it does. A switch says on or off; a tool is there only when its
    // program is installed.
    readonly property var items: [
        {
            id: "dnd",
            title: "Do not disturb",
            icon: Status.dnd ? "bell-off" : "bell",
            letter: "Z",
            toggle: true,
            on: Status.dnd === true,
            there: Status.dnd !== null,
            act: () => Status.setDnd(!Status.dnd)
        },
        {
            id: "night",
            title: "Night light",
            icon: "moon",
            letter: "L",
            toggle: true,
            on: Status.nightLight,
            there: true,
            act: () => Status.setNightLight(!Status.nightLight)
        },
        {
            id: "awake",
            title: "Keep awake",
            icon: "coffee",
            letter: "E",
            toggle: true,
            on: Toggles.keepAwake,
            there: true,
            act: () => Toggles.toggleKeepAwake()
        },
        {
            id: "voice",
            title: "Talk to the model",
            icon: "mic",
            letter: "T",
            toggle: true,
            on: false,
            there: true,
            soon: true,
            act: () => {}
        },
        {
            id: "area",
            title: "Screenshot of an area",
            icon: "scaling",
            letter: "S",
            there: true,
            act: () => Toggles.screenshot(false)
        },
        {
            id: "screen",
            title: "Screenshot of the screen",
            icon: "monitor",
            letter: "A",
            there: true,
            act: () => Toggles.screenshot(true)
        },
        {
            id: "rec",
            title: Toggles.recording ? "Stop recording, " + Toggles.recordTime : "Record an area",
            icon: "video",
            letter: "R",
            there: Toggles.canRecord || Toggles.recording,
            live: Toggles.recording,
            act: () => Toggles.toggleRecord(false)
        },
        {
            id: "recall",
            title: "Record the screen",
            icon: "screen-share",
            letter: "W",
            there: Toggles.canRecord && !Toggles.recording,
            act: () => Toggles.toggleRecord(true)
        },
        {
            id: "colour",
            title: "Pick a colour, copied",
            icon: "target",
            letter: "C",
            there: Toggles.canPick,
            act: () => Toggles.pickColour()
        }
    ]
    readonly property var shown: root.items.filter(it => it.there)
    // Where the switches end and the tools begin, for the hairline.
    readonly property int firstTool: root.shown.findIndex(it => !it.toggle)
    property int at: 0
    // The keys are in use: the one chosen shows its ring and its name.
    property bool keysShown: false
    property int hoverAt: -1
    readonly property int named: root.hoverAt >= 0 ? root.hoverAt : root.keysShown ? root.at : -1

    onShownChanged: root.at = Math.min(root.at, Math.max(0, root.shown.length - 1))

    function run(i) {
        const it = root.shown[i];
        if (!it || it.soon)
            return;
        it.act();
        if (!it.toggle)
            root.done();
    }
    Keys.onPressed: event => {
        const n = root.shown.length;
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
        } else if (event.key === Qt.Key_Escape) {
            root.done();
        } else {
            const i = root.shown.findIndex(it => it.letter === event.text.toUpperCase());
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
                    readonly property bool on: slot.modelData.on === true
                    readonly property bool live: slot.modelData.live === true
                    readonly property bool chosen: root.keysShown && root.at === slot.index
                    readonly property bool gap: slot.index === root.firstTool && slot.index > 0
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
                        color: slot.on ? Theme.accent : slot.live ? Theme.dangerSoft : slotMouse.containsMouse || slot.chosen ? Qt.alpha(Theme.text, 0.09) : "transparent"
                        border.width: slot.chosen ? 2 : 0
                        border.color: slot.on ? Theme.text : Theme.accent
                        opacity: slot.modelData.soon ? 0.45 : 1
                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motionFast
                            }
                        }
                        Icon {
                            anchors.centerIn: parent
                            name: slot.modelData.icon
                            size: 19
                            color: slot.on ? Theme.accentInk : slot.live ? Theme.danger : slot.chosen ? Theme.accent : Theme.subtext
                        }
                    }
                    Accessible.role: slot.modelData.toggle ? Accessible.CheckBox : Accessible.Button
                    Accessible.name: slot.modelData.title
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
    // it: one bubble, moved, never one per icon.
    Rectangle {
        id: tip
        readonly property var item: root.named >= 0 ? rep.itemAt(root.named) : null
        visible: tip.item !== null && tip.item !== undefined && root.shown[root.named] !== undefined
        y: 0
        x: tip.item ? Math.max(0, Math.min(root.width - width, card.x + row.x + tip.item.x + tip.item.width - 20 - width / 2)) : 0
        width: tipRow.implicitWidth + 20
        height: 30
        radius: height / 2
        color: Theme.raised
        border.width: 1
        border.color: Theme.border
        Row {
            id: tipRow
            anchors.centerIn: parent
            spacing: 8
            Label {
                anchors.verticalCenter: parent.verticalCenter
                readonly property var it: root.shown[root.named]
                text: it ? it.title + (it.soon ? ", coming soon" : it.toggle ? (it.on ? ", on" : ", off") : "") : ""
                small: true
                color: Theme.text
            }
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: root.shown[root.named] ? root.shown[root.named].letter : ""
                small: true
                strong: true
                color: Theme.accent
            }
        }
    }
}
