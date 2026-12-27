import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components
import "../../services/KeyboardLogic.js" as KeyboardLogic

// Keyboard on the bar (ADR 0227, after 0190, 0200, 0205): only the answer.
// The layout typing now in large type, the key that switches, and the
// person's layouts as chips: the one typing is filled, Left and Right move
// between them, Enter or a click types with the chosen one. With one
// layout, one quiet way to add another: it opens the list of languages in
// the menu's Keyboard (Setup, Keyboard), where the layouts are ordered and
// removed, the switch, repeat and wait are set, and the touchpad and
// mouse. SUPER+CTRL+K, a right click on the bar's layout, or Shift+K in
// bar mode.
FocusScope {
    id: root
    property Item first: chips
    implicitHeight: col.implicitHeight

    Component.onCompleted: Keyboard.loadCatalogue()

    readonly property int count: Keyboard.layouts.length
    // The chip the keyboard is on: the layouts, then "Add a layout" when
    // there is only one.
    readonly property int slots: count + (count === 1 ? 1 : 0)
    readonly property string line: KeyboardLogic.switchLine(count, Keyboard.switchLabel)

    function pick(i) {
        if (i < root.count) {
            Keyboard.use(i);
        } else {
            Ui.keyboardSettings(true);
        }
    }

    readonly property var hints: {
        const h = [];
        if (root.slots > 1)
            h.push(["←→", "Choose"]);
        if (chips.at >= root.count)
            h.push(["Enter", "Add a layout"]);
        else if (root.count > 1)
            h.push(["Enter", "Type with it"]);
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            title: "Keyboard"
            onBack: Ui.back()
        }

        // The answer: the layout typing now, and the key that switches.
        Item {
            id: summary
            Layout.fillWidth: true
            Layout.bottomMargin: 12
            implicitHeight: sumName.implicitHeight + (sumLine.visible ? sumLine.implicitHeight + 2 : 0)
            Label {
                id: sumName
                anchors.left: parent.left
                anchors.right: parent.right
                text: Keyboard.current ? Keyboard.titleOf(Keyboard.current) : "No layout"
                font.pixelSize: Math.round(26 * Appearance.textScale)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Label {
                id: sumLine
                anchors.top: sumName.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                visible: text !== ""
                text: Keyboard.error !== "" ? Keyboard.error : root.line
                small: true
                wrapMode: Text.Wrap
                color: Keyboard.error !== "" ? Theme.danger : Theme.muted
            }
            Feel {
                busy: Keyboard.busy
                anchors.bottomMargin: -6
            }
        }

        // The layouts as chips; with one, a quiet way to add another.
        FocusScope {
            id: chips
            Layout.fillWidth: true
            implicitHeight: flow.implicitHeight
            activeFocusOnTab: true
            focus: true
            property int at: 0
            onActiveFocusChanged: if (activeFocus)
                chips.at = Math.min(Keyboard.active, Math.max(0, root.slots - 1))
            Accessible.role: Accessible.Grouping
            Accessible.name: "Layouts"
            Accessible.focusable: true
            Keys.onPressed: event => {
                Ui.key(event, true);
                const k = event.key;
                if (k === Qt.Key_Left || k === Qt.Key_H)
                    chips.at = KeyboardLogic.step(chips.at, -1, root.slots);
                else if (k === Qt.Key_Right || k === Qt.Key_L)
                    chips.at = KeyboardLogic.step(chips.at, 1, root.slots);
                else if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space)
                    root.pick(chips.at);
                else
                    return;
                event.accepted = true;
            }

            Flow {
                id: flow
                width: parent.width
                spacing: 8
                Repeater {
                    model: Keyboard.layouts
                    Rectangle {
                        id: chip
                        required property var modelData
                        required property int index
                        readonly property bool on: index === Keyboard.active
                        readonly property bool cursor: chips.activeFocus && index === chips.at
                        width: Math.min(flow.width, chipRow.implicitWidth + 28)
                        height: 44
                        radius: Theme.radiusSmall
                        // Fills only (ADR 0200): the one typing takes the
                        // accent, the keyboard's a soft accent, the rest a
                        // quiet fill.
                        color: on ? Theme.accent : cursor && Ui.keysShown ? Qt.tint(Theme.raised, Theme.cursorFill) : (chipHover.hovered && !Ui.keysShown) ? Qt.tint(Theme.raised, Theme.glassHover) : Theme.raised
                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motion
                            }
                        }
                        Accessible.role: Accessible.RadioButton
                        Accessible.name: Keyboard.titleOf(modelData)
                        Accessible.checked: on
                        HoverHandler {
                            id: chipHover
                        }
                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 10
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: Keyboard.shortOf(chip.modelData.layout)
                                font.family: Theme.font
                                font.features: { "tnum": 1 }
                                font.pixelSize: 12
                                font.weight: Font.Bold
                                color: chip.on ? Theme.accentInk : chip.cursor ? Theme.accent : Theme.subtext
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, flow.width - 70)
                                text: Keyboard.titleOf(chip.modelData)
                                elide: Text.ElideRight
                                strong: chip.on
                                color: chip.on ? Theme.accentInk : Theme.text
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                chips.forceActiveFocus();
                                chips.at = chip.index;
                                root.pick(chip.index);
                            }
                        }
                    }
                }
                // One layout: add another, in the menu's list of languages.
                Rectangle {
                    id: add
                    visible: root.count === 1
                    readonly property bool cursor: chips.activeFocus && chips.at === root.count
                    width: addRow.implicitWidth + 28
                    height: 44
                    radius: Theme.radiusSmall
                    color: cursor && Ui.keysShown ? Theme.cursorFill : (addHover.hovered && !Ui.keysShown) ? Theme.glassHover : "transparent"
                    border.color: cursor ? "transparent" : Theme.border
                    border.width: Theme.borderWidth
                    Accessible.role: Accessible.Button
                    Accessible.name: "Add a layout"
                    HoverHandler {
                        id: addHover
                    }
                    Row {
                        id: addRow
                        anchors.centerIn: parent
                        spacing: 8
                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            name: "plus"
                            size: 22
                            weight: 2
                            color: add.cursor ? Theme.accent : Theme.subtext
                        }
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Add a layout"
                            color: add.cursor ? Theme.accent : Theme.subtext
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.pick(root.count)
                    }
                }
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 12
            hints: root.hints
        }
    }
}
