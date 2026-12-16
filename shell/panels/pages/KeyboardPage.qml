import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components

// Keyboard and touchpad (ADR 0190, 0205), calm and whole (ADR 0200). The
// answer first: the layout typing now, large, and the key that switches.
// Then the layouts in order (Alt+Up and Alt+Down move one, Delete twice
// removes it), a field that adds any layout the system knows ("Persian",
// "ir"), and plain rows that step with Left and Right: the switch, how fast
// a held key repeats and how long it waits. Then the touchpad (only when
// there is one) and the mouse: tap to click, natural scrolling, ignore
// while typing, and speed. Every change applies at once and is kept;
// nothing opens a file. SUPER+CTRL+K, a right click on the bar's layout, or
// the menu.
FocusScope {
    id: root
    property Item first: layoutRows.count > 0 ? layoutRows.itemAt(0) : addField.input
    implicitHeight: col.implicitHeight
    property int picked: 0
    readonly property var results: Keyboard.search(addField.text)

    // The switches people use; any other the system has stays choosable
    // when it is the one set.
    readonly property var common: [
        {
            id: "grp:alt_shift_toggle",
            label: "Alt+Shift"
        },
        {
            id: "grp:toggle",
            label: "Right Alt"
        },
        {
            id: "grp:ctrl_shift_toggle",
            label: "Ctrl+Shift"
        },
        {
            id: "grp:caps_toggle",
            label: "Caps Lock"
        }
    ]
    readonly property var switches: {
        const s = Keyboard.switchKey;
        if (s === "" || common.some(c => c.id === s))
            return common;
        const hit = Keyboard.catalogue.switches.find(c => c.option === s);
        return common.concat([
            {
                id: s,
                label: hit ? hit.title : s
            }
        ]);
    }
    readonly property int switchAt: Math.max(0, switches.findIndex(c => c.id === Keyboard.switchKey))

    // Held keys: the values shown move at once, the change is kept once
    // the steps stop.
    property int rate: Keyboard.repeatRate
    property int delay: Keyboard.repeatDelay
    Connections {
        target: Keyboard
        function onRepeatRateChanged() {
            if (!repeatLater.running)
                root.rate = Keyboard.repeatRate;
        }
        function onRepeatDelayChanged() {
            if (!repeatLater.running)
                root.delay = Keyboard.repeatDelay;
        }
    }
    Timer {
        id: repeatLater
        interval: 400
        onTriggered: root.change("Kept", () => Keyboard.setRepeat(root.rate, root.delay))
    }

    Component.onCompleted: {
        Keyboard.loadCatalogue();
        Pointer.refresh();
    }

    // ADR 0200: what just happened is said on the summary for a moment.
    property string pending: ""
    function change(said, act) {
        root.pending = said;
        act();
    }
    Connections {
        target: Keyboard
        function onBusyChanged() {
            if (!Keyboard.busy && root.pending !== "") {
                if (Keyboard.error === "")
                    summary.say(root.pending);
                root.pending = "";
            }
        }
    }
    Connections {
        target: Pointer
        function onDone(what) {
            const row = ({
                    tap: tapRow,
                    natural: naturalRow,
                    typing: typingRow,
                    mouse: mouseRow,
                    speed: speedRow
                })[what];
            if (row)
                row.say("Kept");
        }
    }

    function addPicked() {
        if (root.results.length === 0)
            return;
        const l = root.results[Math.min(root.picked, root.results.length - 1)];
        root.change("Added " + l.title, () => Keyboard.add(l));
        addField.text = "";
    }

    // The keyboard follows a layout when the list is made again (a move, a
    // removal), and never falls off the panel (ADR 0200).
    property int chosenLayout: -1
    function focusInside() {
        for (let p = root.Window.activeFocusItem; p; p = p.parent)
            if (p === col)
                return true;
        return false;
    }
    Connections {
        target: root.Window
        function onActiveFocusItemChanged() {
            const f = root.Window.activeFocusItem;
            if (f === null || f === root)
                root.refind();
        }
    }
    function refind() {
        Qt.callLater(() => {
            if (root.focusInside())
                return;
            const i = Math.min(root.chosenLayout, layoutRows.count - 1);
            const it = i >= 0 ? layoutRows.itemAt(i) : null;
            (it || addField.input).forceActiveFocus();
        });
    }

    // The keys the chosen row takes, named for what they do.
    readonly property var hints: {
        const f = root.Window.activeFocusItem;
        const h = [];
        if (addField.input.activeFocus)
            h.push(["Enter", "Add"], ["↑↓", "Choose"]);
        else if (f && f.isLayout) {
            if (Keyboard.layouts.length > 1)
                h.push(["Alt+↑↓", "Move"], ["Del", "Remove"]);
        } else if (f && f.toggles)
            h.push(["Enter", "Turn " + (f.on ? "off" : "on")]);
        else if (f && f.steps)
            h.push(["←→", "Change"], ...(f === speedRow && Pointer.speed !== 0 ? [["Enter", "Normal"]] : []));
        h.push(["Esc", Ui.parentPage !== "" ? "Back" : "Close"]);
        return h;
    }
    readonly property string speedWord: Pointer.speed === 0 ? "Normal" : Pointer.speed > 0 ? "Faster +" + Pointer.speed : "Slower −" + (-Pointer.speed)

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

        // The answer first: the layout typing now.
        Item {
            id: summary
            Layout.fillWidth: true
            Layout.bottomMargin: 8
            implicitHeight: sumName.implicitHeight + sumLine.implicitHeight + 2
            property string said: ""
            function say(t) {
                said = t;
                sayTimer.restart();
            }
            Timer {
                id: sayTimer
                interval: 1800
                onTriggered: summary.said = ""
            }
            Label {
                id: sumName
                anchors.left: parent.left
                anchors.right: parent.right
                text: Keyboard.current ? Keyboard.titleOf(Keyboard.current) : "No layout"
                font.pixelSize: Math.round(24 * Appearance.textScale)
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }
            Label {
                id: sumLine
                anchors.top: sumName.bottom
                anchors.topMargin: 2
                anchors.left: parent.left
                anchors.right: parent.right
                text: Keyboard.error !== "" ? Keyboard.error : summary.said !== "" ? "✓ " + summary.said : Keyboard.layouts.length > 1 ? "Typing now · " + (root.switches[root.switchAt] ? root.switches[root.switchAt].label : "") + " switches" : "Typing now · add a second layout to switch"
                small: true
                wrapMode: Text.Wrap
                elide: Text.ElideNone
                color: Keyboard.error !== "" ? Theme.danger : summary.said !== "" ? Theme.success : Theme.muted
            }
            Feel {
                busy: Keyboard.busy
                anchors.bottomMargin: -6
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            text: "Layouts"
            note: Keyboard.layouts.length > 1 ? "the first is used at start" : ""
        }
        Repeater {
            id: layoutRows
            model: Keyboard.layouts
            LayoutRow {
                required property var modelData
                required property int index
                Layout.fillWidth: true
                layout: modelData
                place: index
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
            // Up and Down choose among the results; with none, or past
            // either end, they move on through the panel (ADR 0200).
            Keys.onUpPressed: event => {
                if (root.results.length > 0 && root.picked > 0)
                    root.picked -= 1;
                else
                    event.accepted = false;
            }
            Keys.onDownPressed: event => {
                if (root.results.length > 0 && root.picked < root.results.length - 1)
                    root.picked += 1;
                else
                    event.accepted = false;
            }
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 3 * 36
            visible: root.results.length > 0
            Repeater {
                model: root.results
                Item {
                    id: hit
                    required property var modelData
                    required property int index
                    width: parent ? parent.width : 0
                    implicitHeight: 36
                    Feel {
                        selected: hit.index === root.picked
                    }
                    Icon {
                        id: plus
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        name: "plus"
                        size: 14
                        color: hit.index === root.picked ? Theme.accent : Theme.subtext
                    }
                    Label {
                        anchors.left: plus.right
                        anchors.leftMargin: 10
                        anchors.right: code.left
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        text: hit.modelData.title
                        elide: Text.ElideRight
                    }
                    Label {
                        id: code
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        text: hit.modelData.layout + (hit.modelData.variant ? ":" + hit.modelData.variant : "")
                        small: true
                        font.family: Theme.fontMono
                        color: Theme.muted
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.picked = hit.index;
                            root.addPicked();
                        }
                    }
                }
            }
        }
        // Nothing by that name: say what to try.
        Label {
            Layout.fillWidth: true
            visible: addField.text.trim() !== "" && root.results.length === 0 && Keyboard.hasCatalogue
            text: "No layout by that name. Try the language in English, or its code."
            small: true
            color: Theme.muted
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            text: "Typing"
        }
        PanelRow {
            id: switchRow
            Layout.fillWidth: true
            visible: Keyboard.layouts.length > 1
            icon: "keyboard"
            title: "Switch layouts with"
            value: root.switches[root.switchAt] ? root.switches[root.switchAt].label : ""
            steps: true
            atStart: root.switchAt <= 0
            atEnd: root.switchAt >= root.switches.length - 1
            onStepped: by => {
                const s = root.switches[root.switchAt + by];
                if (s)
                    root.change("Switch with " + s.label, () => Keyboard.setSwitch(s.id));
            }
        }
        PanelRow {
            id: rateRow
            Layout.fillWidth: true
            icon: "rotate"
            title: "Repeat"
            detail: "when a key is held"
            value: root.rate + " a second"
            valueColor: selected ? Theme.accent : Theme.subtext
            steps: true
            atStart: root.rate <= 10
            atEnd: root.rate >= 80
            onStepped: by => {
                root.rate = Math.max(10, Math.min(80, root.rate + 5 * by));
                repeatLater.restart();
            }
        }
        PanelRow {
            id: delayRow
            Layout.fillWidth: true
            icon: "clock"
            title: "Wait"
            detail: "before it repeats"
            value: root.delay + " ms"
            steps: true
            atStart: root.delay <= 150
            atEnd: root.delay >= 900
            onStepped: by => {
                root.delay = Math.max(150, Math.min(900, root.delay + 50 * by));
                repeatLater.restart();
            }
        }
        Field {
            Layout.fillWidth: true
            Layout.topMargin: 4
            placeholder: "Try typing here"
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: Pointer.loaded
            text: Pointer.touchpad ? "Touchpad and mouse" : "Mouse"
            note: Pointer.error !== "" ? Pointer.error : ""
        }
        ToggleRow {
            id: tapRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "pointer"
            title: "Tap to click"
            on: Pointer.tapToClick
            onFlip: Pointer.setTap(!Pointer.tapToClick)
        }
        ToggleRow {
            id: naturalRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "arrow-up"
            title: "Natural scrolling"
            detail: "content follows your fingers"
            on: Pointer.naturalScroll
            onFlip: Pointer.setNatural(!Pointer.naturalScroll)
        }
        ToggleRow {
            id: typingRow
            visible: Pointer.loaded && Pointer.touchpad
            icon: "keyboard"
            title: "Ignore while typing"
            on: Pointer.disableWhileTyping
            onFlip: Pointer.setWhileTyping(!Pointer.disableWhileTyping)
        }
        ToggleRow {
            id: mouseRow
            visible: Pointer.loaded
            icon: "mouse"
            title: Pointer.touchpad ? "Mouse scrolls naturally" : "Natural scrolling"
            detail: Pointer.touchpad ? "" : "content follows the wheel"
            on: Pointer.mouseNaturalScroll
            onFlip: Pointer.setMouseNatural(!Pointer.mouseNaturalScroll)
        }
        PanelRow {
            id: speedRow
            Layout.fillWidth: true
            visible: Pointer.loaded
            icon: "gauge"
            title: "Pointer speed"
            value: root.speedWord
            valueColor: Pointer.speed !== 0 ? Theme.accent : (selected ? Theme.text : Theme.subtext)
            steps: true
            atStart: Pointer.speed <= -10
            atEnd: Pointer.speed >= 10
            onStepped: by => Pointer.setSpeed(Pointer.speed + by)
            onActivated: Pointer.setSpeed(0)
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 10
            hints: root.hints
        }
    }

    // One layout: the two letters the bar shows, its name, "typing" when it
    // is the one in use.
    component LayoutRow: FocusScope {
        id: row
        property var layout
        property int place: 0
        readonly property bool isLayout: true
        readonly property bool typing: place === Keyboard.active
        readonly property bool selected: activeFocus
        property bool armed: false
        Timer {
            id: disarm
            interval: 3000
            onTriggered: row.armed = false
        }
        Feel {
            selected: row.selected
            armed: row.armed
        }
        implicitHeight: 40
        activeFocusOnTab: true
        onActiveFocusChanged: {
            if (activeFocus)
                root.chosenLayout = place;
            else
                armed = false;
        }
        Accessible.role: Accessible.ListItem
        Accessible.name: Keyboard.titleOf(layout) + (typing ? ", typing now" : "")
        Keys.onPressed: event => {
            const many = Keyboard.layouts.length > 1;
            if ((event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) && many) {
                if (row.armed) {
                    row.armed = false;
                    root.change("Removed " + Keyboard.titleOf(row.layout), () => Keyboard.remove(row.place));
                } else {
                    row.armed = true;
                    disarm.restart();
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_Escape && row.armed) {
                row.armed = false;
                event.accepted = true;
            } else if ((event.modifiers & Qt.AltModifier) && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
                const by = event.key === Qt.Key_Up ? -1 : 1;
                const to = row.place + by;
                if (to >= 0 && to < Keyboard.layouts.length) {
                    root.chosenLayout = to;
                    root.change(to === 0 ? Keyboard.titleOf(row.layout) + " is used at start" : "Moved", () => Keyboard.move(row.place, by));
                }
                event.accepted = true;
            } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Right)
                event.accepted = true;
        }
        MouseArea {
            anchors.fill: parent
            onClicked: row.forceActiveFocus()
        }
        // The two letters the bar shows.
        Rectangle {
            id: chip
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: 28
            height: 20
            color: row.typing ? Theme.accent : "transparent"
            border.color: row.typing ? Theme.accent : Theme.border
            border.width: Theme.borderWidth
            Text {
                anchors.centerIn: parent
                text: row.layout ? Keyboard.shortOf(row.layout.layout) : ""
                font.family: Theme.fontMono
                font.pixelSize: 11
                font.weight: Font.Bold
                color: row.typing ? Theme.accentInk : Theme.text
            }
        }
        Label {
            anchors.left: chip.right
            anchors.leftMargin: 12
            anchors.right: tail.left
            anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            text: row.layout ? Keyboard.titleOf(row.layout) : ""
            elide: Text.ElideRight
            color: row.typing || row.selected ? Theme.text : Theme.subtext
        }
        Label {
            id: tail
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: row.armed ? "Delete again to remove" : row.typing ? "Typing" : row.place === 0 ? "At start" : ""
            small: true
            color: row.armed ? Theme.danger : row.typing ? Theme.accent : Theme.muted
        }
    }

    // A plain row that is on or off: Enter, Space, Left or Right flips it.
    component ToggleRow: PanelRow {
        property bool on: false
        readonly property bool toggles: true
        signal flip
        Layout.fillWidth: true
        value: on ? "On" : "Off"
        valueColor: on ? Theme.accent : (selected ? Theme.text : Theme.subtext)
        steps: true
        atStart: !on
        atEnd: on
        onStepped: by => {
            if ((by > 0) !== on)
                flip();
        }
        onActivated: flip()
    }
}
