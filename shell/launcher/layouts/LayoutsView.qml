import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Layouts, a page of the menu (ADR 0370), from System's Look: the five
// layouts for the workspace in front as pictures, then the layout a new
// workspace takes on each kind of screen, then the windows (dialogs float,
// one window on a wide screen) and the bar's glyph. Every change applies
// at once and is kept (`simurvan layouts set` and `config`). The header is
// the name alone; a lit card or row is the soft fill, never a line; one
// light (ADR 0346). Up and Down move between rows, Left and Right between
// the pictures or through a row's choices, Enter or Space chooses; Esc
// closes the menu, Backspace goes back to System (ADR 0342).
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back

    Component.onCompleted: Qt.callLater(() => cards.itemAt(Math.max(0, Layouts.names.indexOf(Layouts.current))).forceActiveFocus())

    function move(forward) {
        const cur = root.Window.activeFocusItem;
        // From a picture, Up and Down leave the row of pictures.
        let from = cur;
        if (cur && cur.isCard)
            from = forward ? cards.itemAt(cards.count - 1) : cards.itemAt(0);
        const next = from ? from.nextItemInFocusChain(forward) : null;
        if (next && root.holds(next))
            next.forceActiveFocus();
    }
    function holds(item) {
        for (let p = item; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    Keys.onPressed: event => {
        Ui.key(event, true);
        const k = event.key;
        Ui.keysShown = true;
        if (k === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (k === Qt.Key_Backspace)
            root.back();
        else if (k === Qt.Key_Down || k === Qt.Key_J)
            move(true);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            move(false);
        else
            return;
        event.accepted = true;
    }

    // A row that steps through a list of choices, round at neither end.
    function stepIn(list, now, by) {
        const i = list.indexOf(now);
        return list[Math.max(0, Math.min(list.length - 1, (i < 0 ? 0 : i) + by))];
    }
    readonly property var barChoices: ["always", "changed", "never"]
    readonly property var barWords: ({ always: "Always", changed: "Only when changed", never: "Never" })
    readonly property string barNow: Layouts.barShow === "" ? "always" : Layouts.barShow

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            title: "Layouts"
            showBack: true
            onBack: root.back()
        }
        // What went wrong, quietly, until the next change.
        Label {
            Layout.fillWidth: true
            visible: Layouts.error !== ""
            text: Layouts.error
            small: true
            wrapMode: Text.Wrap
            color: Theme.muted
        }

        SectionTitle {
            Layout.fillWidth: true
            text: "This workspace"
            note: Layouts.focusedId > 0 ? String(Layouts.focusedId) : ""
        }
        Row {
            id: cardRow
            Layout.fillWidth: true
            spacing: 6
            readonly property real cardWidth: Math.floor((width - spacing * 4) / 5)
            Repeater {
                id: cards
                model: Layouts.names
                FocusScope {
                    id: card
                    required property string modelData
                    required property int index
                    readonly property bool isCard: true
                    readonly property bool chosen: Layouts.current === modelData
                    readonly property bool selected: activeFocus
                    width: cardRow.cardWidth
                    height: 92
                    activeFocusOnTab: true
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: Layouts.title(modelData)
                    Accessible.checked: chosen
                    Accessible.onPressAction: Layouts.set(card.modelData)
                    Accessible.onToggleAction: Layouts.set(card.modelData)
                    Keys.onPressed: event => {
                        Ui.key(event, true);
                        const k = event.key;
                        const side = k === Qt.Key_Right || k === Qt.Key_L ? 1 : (k === Qt.Key_Left || k === Qt.Key_H ? -1 : 0);
                        if (k === Qt.Key_Return || k === Qt.Key_Enter || k === Qt.Key_Space)
                            Layouts.set(card.modelData);
                        else if (side !== 0) {
                            // Sideways along the pictures; the ends stay put.
                            const to = cards.itemAt(card.index + side);
                            if (to)
                                to.forceActiveFocus();
                        } else
                            return;
                        Ui.keysShown = true;
                        event.accepted = true;
                    }
                    // The menu's answer: the soft glass under the pointer
                    // or the keys, one at a time (ADR 0346).
                    Feel {
                        anchors.leftMargin: 0
                        anchors.rightMargin: 0
                        selected: card.selected
                    }
                    Icon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 16
                        name: Layouts.glyph(card.modelData)
                        size: 32
                        weight: 1.5
                        color: card.chosen ? Theme.accent : (card.selected ? Theme.text : Theme.subtext)
                    }
                    Label {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 14
                        text: Layouts.title(card.modelData)
                        strong: card.chosen
                        color: card.chosen || card.selected ? Theme.text : Theme.subtext
                    }
                    // The workspace's layout: a check, as a kept switch.
                    Icon {
                        visible: card.chosen
                        anchors.top: parent.top
                        anchors.right: parent.right
                        anchors.margins: 8
                        name: "check"
                        size: 14
                        color: Theme.accent
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            card.forceActiveFocus();
                            Layouts.set(card.modelData);
                        }
                    }
                }
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 8
            text: "Screens"
        }
        ScreenRow {
            shape: "wide"
            icon: "screen-wide"
            title: "Wide screens"
        }
        ScreenRow {
            shape: "tall"
            icon: "screen-tall"
            title: "Tall screens"
        }
        ScreenRow {
            shape: "other"
            icon: "monitor"
            title: "Other screens"
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 8
            text: "Window rules"
        }
        PanelRow {
            id: dialogsRow
            Layout.fillWidth: true
            icon: "app-window"
            title: "Dialogs float"
            spoken: "centred"
            value: Layouts.dialogs ? "Enabled" : "Disabled"
            valueColor: Layouts.dialogs ? Theme.accent : Theme.muted
            tick: Layouts.dialogs
            onActivated: Layouts.config("dialogs", Layouts.dialogs ? "off" : "on")
        }
        PanelRow {
            id: singleRow
            Layout.fillWidth: true
            icon: "scaling"
            title: "One window on a wide screen"
            value: Layouts.single === "full" ? "Full width" : "Centred"
            valueColor: selected ? Theme.text : Theme.subtext
            steps: true
            atStart: Layouts.single === "centred"
            atEnd: Layouts.single === "full"
            onStepped: by => Layouts.config("single", by > 0 ? "full" : "centred")
            onActivated: Layouts.config("single", Layouts.single === "full" ? "centred" : "full")
        }
        PanelRow {
            id: barRow
            Layout.fillWidth: true
            icon: "layout-grid"
            title: "Show on bar"
            value: root.barWords[root.barNow]
            valueColor: selected ? Theme.text : Theme.subtext
            steps: true
            atStart: root.barNow === root.barChoices[0]
            atEnd: root.barNow === root.barChoices[root.barChoices.length - 1]
            onStepped: by => Layouts.config("bar", root.stepIn(root.barChoices, root.barNow, by))
            onActivated: Layouts.config("bar", root.stepIn(root.barChoices, root.barNow, 1) === root.barNow ? root.barChoices[0] : root.stepIn(root.barChoices, root.barNow, 1))
        }
    }

    // A kind of screen and the layout its new workspaces take: Left and
    // Right step through the five, Enter the next.
    component ScreenRow: PanelRow {
        property string shape: "other"
        readonly property string now: Layouts.screenLayout(shape)
        readonly property int at: Layouts.names.indexOf(now)
        Layout.fillWidth: true
        value: Layouts.title(now)
        valueColor: selected ? Theme.text : Theme.subtext
        steps: true
        atStart: at <= 0
        atEnd: at >= Layouts.names.length - 1
        onStepped: by => Layouts.config(shape, root.stepIn(Layouts.names, now, by))
        onActivated: Layouts.config(shape, Layouts.names[(at + 1) % Layouts.names.length])
    }
}
