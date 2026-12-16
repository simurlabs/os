import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Keyboard (ADR 0190): the layouts you type with, in order, the key that
// switches between them, and how a held key repeats. Any layout the system
// knows can be added: search it by name or code ("Persian",
// "ir"). Every change applies at once and is kept; nothing opens
// a file. SUPER+CTRL+K, a right click on the bar's layout, or the menu.
FocusScope {
    id: root
    property Item first: addField.input
    implicitHeight: col.implicitHeight
    property int picked: 0
    readonly property var results: Keyboard.search(addField.text)

    // The switches people use; any other the system has stays choosable
    // when it is the one set.
    readonly property var common: [
        { id: "grp:alt_shift_toggle", label: "Alt+Shift" },
        { id: "grp:win_space_toggle", label: "SUPER+Space" },
        { id: "grp:ctrl_shift_toggle", label: "Ctrl+Shift" },
        { id: "grp:caps_toggle", label: "Caps Lock" }
    ]
    readonly property var switches: {
        const s = Keyboard.switchKey;
        if (s === "" || common.some(c => c.id === s)) return common;
        const hit = Keyboard.catalogue.switches.find(c => c.option === s);
        return common.concat([{ id: s, label: hit ? hit.title : s }]);
    }

    Component.onCompleted: Keyboard.loadCatalogue()

    function addPicked() {
        if (root.results.length === 0) return;
        Keyboard.add(root.results[Math.min(root.picked, root.results.length - 1)]);
        addField.text = "";
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Keyboard"; onBack: Ui.back() }

        SectionTitle {
            Layout.fillWidth: true
            text: "Layouts"
            note: Keyboard.layouts.length > 1 ? "the first is used at start" : ""
        }
        Repeater {
            model: Keyboard.layouts
            Rectangle {
                id: row
                required property var modelData
                required property int index
                readonly property bool typing: index === Keyboard.active
                Layout.fillWidth: true
                implicitHeight: 44
                color: typing ? Theme.accentSoft : (rowMouse.containsMouse ? Theme.raised : "transparent")
                activeFocusOnTab: true
                Accessible.role: Accessible.ListItem
                Accessible.name: Keyboard.titleOf(modelData) + (typing ? ", typing now" : "")
                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Delete) { Keyboard.remove(index); event.accepted = true; }
                    else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_Up) { Keyboard.move(index, -1); event.accepted = true; }
                    else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_Down) { Keyboard.move(index, 1); event.accepted = true; }
                }
                MouseArea { id: rowMouse; anchors.fill: parent; hoverEnabled: true; onClicked: row.forceActiveFocus() }
                // The two letters the bar shows.
                Rectangle {
                    id: chip
                    anchors.left: parent.left
                    anchors.leftMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    width: 30; height: 22
                    color: row.typing ? Theme.accent : Theme.raised
                    border.color: row.typing ? Theme.accent : Theme.border
                    border.width: Theme.borderWidth
                    Text {
                        anchors.centerIn: parent
                        text: Keyboard.shortOf(row.modelData.layout)
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        font.weight: Font.Bold
                        color: row.typing ? Theme.accentInk : Theme.text
                    }
                }
                Column {
                    anchors.left: chip.right
                    anchors.leftMargin: 12
                    anchors.right: tools.left
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    Label {
                        width: parent.width
                        text: Keyboard.titleOf(row.modelData)
                        strong: row.typing
                        color: row.typing ? Theme.accent : Theme.text
                    }
                    Label {
                        width: parent.width
                        visible: text !== ""
                        // Its xkb name: us, ir · pes_keypad.
                        text: row.modelData.layout + (row.modelData.variant ? " · " + row.modelData.variant : "")
                        font.family: Theme.fontMono
                        small: true
                        color: Theme.muted
                    }
                }
                Row {
                    id: tools
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2
                    IconButton { name: "arrow-up"; label: "Move up"; enabled: row.index > 0; onClicked: Keyboard.move(row.index, -1) }
                    IconButton { name: "arrow-down"; label: "Move down"; enabled: row.index < Keyboard.layouts.length - 1; onClicked: Keyboard.move(row.index, 1) }
                    IconButton { name: "x"; label: "Remove"; enabled: Keyboard.layouts.length > 1; onClicked: Keyboard.remove(row.index) }
                }
                FocusRing {}
            }
        }

        // Add: type a language, Enter adds the one picked.
        Field {
            id: addField
            Layout.fillWidth: true
            Layout.topMargin: 4
            placeholder: Keyboard.layouts.length >= 4 ? "Four layouts at most: remove one to add another" : "Add a layout: Persian, German, ar…"
            onTextChanged: root.picked = 0
            onAccepted: root.addPicked()
            forwardKeys: [Qt.Key_Up, Qt.Key_Down]
            Keys.onUpPressed: root.picked = Math.max(0, root.picked - 1)
            Keys.onDownPressed: root.picked = Math.min(root.results.length - 1, root.picked + 1)
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 220
            visible: root.results.length > 0
            Repeater {
                model: root.results
                ListRow {
                    required property var modelData
                    required property int index
                    width: parent ? parent.width : 0
                    title: modelData.title
                    detail: modelData.layout + (modelData.variant ? ":" + modelData.variant : "")
                    current: index === root.picked
                    leading: Component { Icon { name: "plus"; color: Theme.subtext } }
                    onActivated: { Keyboard.add(modelData); addField.text = ""; }
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: addField.text.trim() !== "" && root.results.length === 0 && Keyboard.hasCatalogue
            text: "No layout by that name."
            color: Theme.muted
        }

        SectionTitle { Layout.fillWidth: true; Layout.topMargin: 6; text: "Switch layouts with"; visible: Keyboard.layouts.length > 1 }
        Segmented {
            Layout.fillWidth: true
            visible: Keyboard.layouts.length > 1
            label: "Switch layouts with"
            options: root.switches
            current: Keyboard.switchKey
            onChosen: id => Keyboard.setSwitch(id)
        }

        SectionTitle { Layout.fillWidth: true; Layout.topMargin: 6; text: "Held keys" }
        SliderRow {
            Layout.fillWidth: true
            icon: "rotate"
            label: "Repeat rate"
            minimum: 10
            value: Keyboard.repeatRate
            valueText: Math.round(value) + "/s"
            onMoved: v => { rate.value = v; repeatLater.restart(); }
            id: rate
        }
        SliderRow {
            id: delay
            Layout.fillWidth: true
            icon: "clock"
            label: "Delay before repeating"
            // 150 to 900 ms across the track.
            value: Math.round((Keyboard.repeatDelay - 150) / 7.5)
            valueText: Math.round(150 + value * 7.5) + " ms"
            onMoved: v => { delay.value = v; repeatLater.restart(); }
        }
        // Slider moves are kept once the hand stops, not on every step.
        Timer {
            id: repeatLater
            interval: 400
            onTriggered: Keyboard.setRepeat(Math.max(10, Math.round(rate.value)), Math.round(150 + delay.value * 7.5))
        }
        Field {
            Layout.fillWidth: true
            placeholder: "Try typing here"
        }

        Label {
            Layout.fillWidth: true
            visible: Keyboard.error !== ""
            text: Keyboard.error
            color: Theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }
        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["Enter", "Add"], ["Alt+↑↓", "Order"], ["Del", "Remove"], ["Esc", Ui.parentPage !== "" ? "Back" : "Close"]]
        }
    }
}
