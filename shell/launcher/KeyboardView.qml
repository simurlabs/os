import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import qs.services
import qs.components
import "../services/KeyboardLogic.js" as KeyboardLogic

// Keyboard, inside the Simurvan menu (ADR 0227; Setup, Keyboard), as
// Appearance is (ADR 0195): the menu's card turns into it, Esc goes back.
// First "Typing": the layout typing now; Enter opens the list of languages
// (type to find one: "Persian", "fa", "German"), each with its layouts as
// chips; Enter adds the chosen one, the ones already added are marked.
// Then the person's layouts in order (Alt+Up and Alt+Down move one, Delete
// twice removes it), the switch, how fast a held key repeats and how long
// it waits, and the touchpad (only when there is one) and the mouse: tap to
// click, natural scrolling, ignore while typing, and speed (ADR 0190, 0205,
// 0200). Every change applies at once and is kept; nothing opens a file.
// One drawer at a time: while the list is open the rows below it rest.
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back

    // "" or "typing": the one drawer.
    property string drawer: ""
    function openTyping() {
        root.drawer = "typing";
        langs.picked = -1;
        langs.at = -1;
        Qt.callLater(() => search.input.forceActiveFocus());
    }
    function closeTyping() {
        root.drawer = "";
        search.text = "";
        typingRow.forceActiveFocus();
    }
    readonly property var languages: root.drawer === "typing" ? Keyboard.languages(search.text) : []

    // The switches: the common four and the one set when it is another.
    readonly property var switches: KeyboardLogic.switches(Keyboard.switchKey, Keyboard.catalogue.switches)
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
        // The bar's "Add a layout" opens straight on the list.
        if (Ui.keyboardTyping) {
            Ui.keyboardTyping = false;
            root.openTyping();
        } else {
            typingRow.forceActiveFocus();
        }
    }

    // ADR 0200: what just happened is said on the Typing row for a moment.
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
                    typingRow.say(root.pending);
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
                    typing: whileTypingRow,
                    mouse: mouseRow,
                    speed: speedRow
                })[what];
            if (row)
                row.say("Kept");
        }
    }

    // Add the chip the keyboard is on, in the language chosen.
    function addAt(li, ci) {
        const lang = root.languages[li];
        const l = lang ? lang.layouts[ci] : null;
        if (!l)
            return;
        if (l.added) {
            typingRow.say(l.title + " is added");
            return;
        }
        root.change("Added " + l.title, () => Keyboard.add(l));
    }

    // Up/Down (J/K, Tab) move through the rows, as on a panel; Esc closes
    // the list, then goes back to the menu.
    function move(forward) {
        const cur = root.Window.activeFocusItem;
        const next = cur ? cur.nextItemInFocusChain(forward) : null;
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
        const k = event.key;
        Ui.keysShown = true;
        // Esc closes the whole menu, from any page (ADR 0342); Backspace
        // goes back one level: the drawer, then the page.
        if (k === Qt.Key_Escape) {
            Ui.launcherOpen = false;
        } else if (k === Qt.Key_Backspace) {
            if (root.drawer !== "")
                root.closeTyping();
            else
                root.back();
        } else if (k === Qt.Key_Down || k === Qt.Key_J)
            move(true);
        else if (k === Qt.Key_Up || k === Qt.Key_K)
            move(false);
        else
            return;
        event.accepted = true;
    }

    // The keyboard follows a layout when the list is made again (a move, a
    // removal), and never falls off the page (ADR 0200).
    property int chosenLayout: -1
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
            if (root.holds(root.Window.activeFocusItem))
                return;
            const i = Math.min(root.chosenLayout, layoutRows.count - 1);
            const it = i >= 0 ? layoutRows.itemAt(i) : null;
            (it || typingRow).forceActiveFocus();
        });
    }

    // The keys the chosen row takes, named for what they do.
    readonly property var hints: {
        const f = root.Window.activeFocusItem;
        const h = [];
        if (search.input.activeFocus)
            h.push(["↑↓", "Language"], ...(langs.picked >= 0 ? [["←→", "Layout"], ["Enter", "Add"]] : []), ["Backspace", "Close the list"]);
        else if (f === typingRow)
            h.push(["Enter", root.drawer === "" ? "Languages" : "Close the list"]);
        else if (f && f.isLayout) {
            if (Keyboard.layouts.length > 1)
                h.push(["Alt+↑↓", "Move"], ["Del", "Remove"]);
        } else if (f && f.toggles)
            h.push(["Enter", "Turn " + (f.on ? "off" : "on")]);
        else if (f && f.steps)
            h.push(["←→", "Change"], ...(f === speedRow && Pointer.speed !== 0 ? [["Enter", "Normal"]] : []));
        // Backspace goes back one level, Esc closes the menu (ADR 0342).
        if (!search.input.activeFocus)
            h.push(["Backspace", root.drawer !== "" ? "Close the list" : "Back"]);
        h.push(["Esc", "Close the menu"]);
        return h;
    }
    readonly property string speedWord: Pointer.speed === 0 ? "Normal" : Pointer.speed > 0 ? "Faster +" + Pointer.speed : "Slower −" + (-Pointer.speed)

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            title: "Keyboard"
            showBack: true
            onBack: root.back()
        }

        // Typing: the layout typing now; Enter opens the languages.
        PanelRow {
            id: typingRow
            Layout.fillWidth: true
            icon: "languages"
            title: "Typing"
            value: Keyboard.current ? Keyboard.titleOf(Keyboard.current) : "No layout"
            valueColor: root.drawer !== "" || selected ? Theme.accent : Theme.text
            onActivated: root.drawer === "" ? root.openTyping() : root.closeTyping()
        }
        Label {
            Layout.fillWidth: true
            visible: Keyboard.error !== ""
            text: Keyboard.error
            small: true
            wrapMode: Text.Wrap
            color: Theme.danger
        }

        // The list of languages: the one drawer.
        ColumnLayout {
            id: typing
            Layout.fillWidth: true
            Layout.bottomMargin: 6
            visible: root.drawer === "typing"
            spacing: 6

            Field {
                id: search
                Layout.fillWidth: true
                placeholder: Keyboard.layouts.length >= 4 ? "Four layouts at most: remove one to add another" : "Find a language: Persian, fa, German…"
                forwardKeys: [langs]
                // Nothing typed: the languages, none opened yet; typed:
                // the first found opens on its first layout not added.
                onTextChanged: {
                    langs.picked = text.trim() === "" ? -1 : 0;
                    langs.at = -1;
                    list.contentY = 0;
                }
                onAccepted: root.addAt(langs.picked, langs.cur)
            }
            // Keys the field passes on: Up/Down choose the language,
            // Left/Right its layout, Esc closes the list.
            Item {
                id: langs
                property int picked: 0
                // The layout chip chosen; -1 is the first one not added
                // yet, kept so when the list arrives after the words.
                property int at: -1
                readonly property int cur: at >= 0 ? at : KeyboardLogic.firstFree(root.languages[picked])
                Keys.onPressed: event => {
                    const k = event.key;
                    const n = root.languages.length;
                    const lang = root.languages[langs.picked];
                    if (k === Qt.Key_Down || k === Qt.Key_Up) {
                        langs.picked = langs.picked < 0 ? 0 : KeyboardLogic.step(langs.picked, k === Qt.Key_Down ? 1 : -1, n);
                        langs.at = -1;
                        Qt.callLater(() => list.reveal(langRows.itemAt(langs.picked)));
                    } else if ((k === Qt.Key_Left || k === Qt.Key_Right) && lang) {
                        // The chips are mirrored in a right-to-left menu:
                        // the arrow moves the way they are drawn (ADR 0255).
                        langs.at = KeyboardLogic.step(langs.cur, (k === Qt.Key_Right) !== root.LayoutMirroring.enabled ? 1 : -1, lang.layouts.length);
                    } else if (k === Qt.Key_Escape) {
                        Ui.keysShown = true;
                        Ui.launcherOpen = false;
                    } else if (k === Qt.Key_Backspace && search.text === "") {
                        // Words in the search erase; with none, back one
                        // level (ADR 0342).
                        Ui.keysShown = true;
                        root.closeTyping();
                    } else
                        return;
                    event.accepted = true;
                }
            }
            ScrollList {
                id: list
                Layout.fillWidth: true
                maxHeight: 360
                spacing: 2
                Repeater {
                    id: langRows
                    model: root.languages
                    Item {
                        id: lang
                        required property var modelData
                        required property int index
                        readonly property bool open: index === langs.picked
                        width: parent ? parent.width : 0
                        implicitHeight: 40 + (open ? chipFlow.implicitHeight + 10 : 0)
                        Feel {
                            selected: lang.open
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                langs.picked = lang.index;
                                langs.at = -1;
                                search.input.forceActiveFocus();
                            }
                        }
                        Label {
                            id: langName
                            x: 10
                            y: 0
                            height: 40
                            width: parent.width - 20 - langCount.implicitWidth - 12
                            verticalAlignment: Text.AlignVCenter
                            text: lang.modelData.title
                            elide: Text.ElideRight
                            strong: lang.open
                            color: lang.open ? Theme.text : Theme.subtext
                        }
                        Label {
                            id: langCount
                            anchors.right: parent.right
                            anchors.rightMargin: 10
                            y: 0
                            height: 40
                            verticalAlignment: Text.AlignVCenter
                            text: lang.modelData.mine ? "Added" : lang.modelData.layouts.length > 1 ? lang.modelData.layouts.length + " layouts" : ""
                            small: true
                            color: lang.modelData.mine ? Theme.accent : Theme.muted
                        }
                        // Its layouts as chips, only for the chosen language.
                        Flow {
                            id: chipFlow
                            visible: lang.open
                            x: 10
                            y: 40
                            width: parent.width - 20
                            spacing: 6
                            Repeater {
                                model: lang.open ? lang.modelData.layouts : []
                                Rectangle {
                                    id: chip
                                    required property var modelData
                                    required property int index
                                    readonly property bool cursor: search.input.activeFocus && index === langs.cur
                                    width: Math.min(chipFlow.width, chipRow.implicitWidth + 20)
                                    height: 30
                                    radius: Theme.radiusSmall
                                    // Fills only: the keyboard's chip a soft
                                    // accent; one already added says so.
                                    color: cursor ? Theme.accentSoft : chipHover.hovered ? Qt.tint(Theme.surface, Theme.glassHover) : Theme.surface
                                    Accessible.role: Accessible.Button
                                    Accessible.name: modelData.title + (modelData.added ? ", added" : "")
                                    HoverHandler {
                                        id: chipHover
                                    }
                                    Row {
                                        id: chipRow
                                        anchors.centerIn: parent
                                        spacing: 6
                                        Icon {
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: chip.modelData.added
                                            name: "check"
                                            size: 16
                                            weight: 2
                                            color: Theme.accent
                                        }
                                        Label {
                                            anchors.verticalCenter: parent.verticalCenter
                                            width: Math.min(implicitWidth, chipFlow.width - 46)
                                            text: chip.modelData.label
                                            small: true
                                            elide: Text.ElideRight
                                            strong: chip.cursor
                                            color: chip.modelData.added || chip.cursor ? Theme.accent : Theme.text
                                        }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            langs.at = chip.index;
                                            search.input.forceActiveFocus();
                                            root.addAt(lang.index, chip.index);
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            // Nothing by that name: say what to try.
            Label {
                Layout.fillWidth: true
                visible: search.text.trim() !== "" && root.languages.length === 0 && Keyboard.hasCatalogue
                text: "No language by that name. Try it in English, or its code."
                small: true
                color: Theme.muted
            }
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 8
            text: "Your layouts"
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

        // The rest rests while the list of languages is open.
        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: root.drawer === ""
            text: "Keys"
        }
        PanelRow {
            id: switchRow
            Layout.fillWidth: true
            visible: root.drawer === "" && Keyboard.layouts.length > 1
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
            visible: root.drawer === ""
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
            visible: root.drawer === ""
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
            visible: root.drawer === ""
            placeholder: "Try typing here"
        }

        SectionTitle {
            Layout.fillWidth: true
            Layout.topMargin: 10
            visible: root.drawer === "" && Pointer.loaded
            text: Pointer.touchpad ? "Touchpad and mouse" : "Mouse"
            note: Pointer.error !== "" ? Pointer.error : ""
        }
        ToggleRow {
            id: tapRow
            visible: root.drawer === "" && Pointer.loaded && Pointer.touchpad
            icon: "pointer"
            title: "Tap to click"
            on: Pointer.tapToClick
            onFlip: Pointer.setTap(!Pointer.tapToClick)
        }
        ToggleRow {
            id: naturalRow
            visible: root.drawer === "" && Pointer.loaded && Pointer.touchpad
            icon: "arrow-up"
            title: "Natural scrolling"
            detail: "content follows your fingers"
            on: Pointer.naturalScroll
            onFlip: Pointer.setNatural(!Pointer.naturalScroll)
        }
        ToggleRow {
            id: whileTypingRow
            visible: root.drawer === "" && Pointer.loaded && Pointer.touchpad
            icon: "keyboard"
            title: "Ignore while typing"
            on: Pointer.disableWhileTyping
            onFlip: Pointer.setWhileTyping(!Pointer.disableWhileTyping)
        }
        ToggleRow {
            id: mouseRow
            visible: root.drawer === "" && Pointer.loaded
            icon: "mouse"
            title: Pointer.touchpad ? "Mouse scrolls naturally" : "Natural scrolling"
            detail: Pointer.touchpad ? "" : "content follows the wheel"
            on: Pointer.mouseNaturalScroll
            onFlip: Pointer.setMouseNatural(!Pointer.mouseNaturalScroll)
        }
        PanelRow {
            id: speedRow
            Layout.fillWidth: true
            visible: root.drawer === "" && Pointer.loaded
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
            // Delete only: Backspace is back (ADR 0342).
            if (event.key === Qt.Key_Delete && many) {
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
            anchors.leftMargin: 2
            anchors.verticalCenter: parent.verticalCenter
            width: 28
            height: 20
            color: row.typing ? Theme.accent : "transparent"
            border.color: row.typing ? Theme.accent : Theme.border
            border.width: Theme.borderWidth
            Text {
                anchors.centerIn: parent
                text: row.layout ? Keyboard.shortOf(row.layout.layout) : ""
                font.family: Theme.font
                font.features: { "tnum": 1 }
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
            anchors.rightMargin: 8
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
