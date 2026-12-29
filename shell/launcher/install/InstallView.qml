import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Install, the menu's Install tab (ADR 0234, ADR 0258): the apps of the
// list by section, any package of the enabled repositories by its name or
// what it does, and what you installed, each to add or remove.
//
// Packages (ADR 0362), after a gap below the sections and before
// Installed by you: every package of the enabled repositories A to Z,
// read from the list file the package hook keeps (services/Installs.qml),
// the count in the search field. A package row is the one shared package
// glyph, its name and its state (Install, Installed, or the job's word);
// its Install or Remove first shows the sheet below. The search's
// packages, after the list's own apps, are the same rows. While
// MULTILIB=off, the 32-bit packages switch row comes first. The row lit
// is a soft fill alone: no ring, no accent.
//
// At the top Back, the title and a search field that has the keys when
// the page opens. With no words: the sections on the starting edge with
// how many of each are installed, then Installed by you; the apps of the
// one chosen beside them, each a tile, its name, one line on what it is,
// its size and one button. With words: the list's apps that answer them
// first, then Packages, best first (the name itself, names that start
// with the words, graphical apps, then the descriptions), each a package
// row (below). A package's Install or Remove
// first shows what comes with it or leaves with it, the download and the
// room it takes; Simurvan's own packages and one another package needs
// say why they stay. One job at a time; its own words show under the
// list while it runs (while it only waits for the password it can be
// called off), then how it ended. Offline, or with no package list yet,
// the list's apps still show and the page says why the rest waits. The
// search, the sizes and the work are `simurvan apps` (services/
// Installs.qml); this page runs nothing itself.
//
// Keys (ADR 0255): typing goes to the search field from anywhere on the
// page; Up and Down choose a row, Enter or Space installs or removes the
// one chosen (Enter from the field too), Left and Right change the
// section while the field is empty or the page has the keys, Esc clears
// the words, then goes back. Tab walks Back, the field and each row's
// button, then the menu's tabs. In the sheet Enter confirms, Esc calls it
// off and Tab moves between its two buttons. The row chosen wears the
// accent ring while the page has the keys.
FocusScope {
    id: root
    implicitHeight: col.implicitHeight
    signal back

    // The section to open on ("languages" from "install:languages"), or
    // "mine" for Installed by you.
    property string section: ""
    readonly property string current: root.section !== "" ? root.section : (Installs.sections.length > 0 ? Installs.sections[0].id : "")
    readonly property string words: field.text.trim()
    readonly property bool searching: root.words !== ""
    readonly property bool sheetShown: Installs.asking !== ""
    // The rail: each section, then (after a gap) Packages, then Installed
    // by you.
    readonly property var railIds: Installs.sections.map(s => s.id).concat(["packages", "mine"])
    // A count as the field says it: 15,849.
    function grouped(n) {
        return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",");
    }

    // What the list shows, each row { kind, ... }: "app" (the list's),
    // "pkg" (a repository's), "mine", "head" (a section's name) or "note".
    readonly property var rows: {
        if (root.searching) {
            const out = [];
            const picked = Installs.match(root.words);
            const shown = {};
            for (const a of picked) {
                out.push({ kind: "app", app: a });
                shown[a.id] = true;
            }
            out.push({ kind: "head", text: "Packages" });
            if (!Installs.online)
                out.push({ kind: "note", text: "You are offline: what is here shows, installing waits for the internet" });
            let n = 0;
            for (const p of Installs.found)
                if (!(p.curated && shown[p.curated])) {
                    out.push({ kind: "plain", pkg: p });
                    n++;
                }
            if (Installs.findState === "nodb")
                out.push({ kind: "note", text: "The package list is not downloaded yet; it comes with the first update" });
            else if (Installs.findState === "failed")
                out.push({ kind: "note", text: "The repositories could not be searched; the list's apps still work" });
            else if (n === 0 && Installs.findState === "searching")
                out.push({ kind: "note", text: "Searching the repositories" });
            else if (n === 0 && Installs.findState === "ok" && Installs.found.length > 0)
                out.push({ kind: "note", text: "Nothing else in the repositories" });
            else if (n === 0 && Installs.findState === "ok")
                out.push({ kind: "note", text: "No package answers \u201c" + root.words + "\u201d" });
            else if (Installs.total > Installs.found.length)
                out.push({ kind: "note", text: (Installs.total - Installs.found.length) + " more: another word narrows them" });
            return out;
        }
        if (root.current === "packages") {
            const out = [];
            if (Installs.multilibOff)
                out.push({ kind: "switch" });
            if (!Installs.packagesLoaded)
                out.push({ kind: "note", text: "Reading the package list" });
            else if (Installs.packages.length === 0)
                out.push({ kind: "note", text: "The package list is not downloaded yet; it comes with the first update" });
            for (const p of Installs.packages)
                out.push({ kind: "plain", pkg: p });
            return out;
        }
        if (root.current === "mine") {
            if (Installs.mine.length === 0)
                return [{ kind: "note", text: Installs.mineLoaded ? "Nothing yet: what you install shows here" : "Reading what you installed" }];
            return Installs.mine.map(m => ({ kind: "mine", mine: m }));
        }
        return Installs.inSection(root.current).map(a => ({ kind: "app", app: a }));
    }
    property int sel: 0
    // The row chosen by what it is, so new results or a note coming in
    // above it never move the choice to another row; and whether the
    // keys are on a row's button, so they stay there when the rows are
    // made again.
    property string selKey: ""
    property bool onRow: false
    onSelChanged: root.selKey = root.selectable(root.sel) ? root.rowKey(root.rows[root.sel]) : ""
    onRowsChanged: {
        let at = -1;
        if (root.selKey !== "")
            for (let i = 0; i < root.rows.length && at < 0; i++)
                if (root.selectable(i) && root.rowKey(root.rows[i]) === root.selKey)
                    at = i;
        root.sel = at >= 0 ? at : root.nearest(Math.min(root.sel, root.rows.length - 1), 1);
        if (root.onRow)
            Qt.callLater(root.backToRow);
    }
    onCurrentChanged: root.sel = root.nearest(0, 1)
    function rowKey(r) {
        return r.kind + ":" + root.rowId(r);
    }
    // The keys back on the chosen row's button, once the list has made it.
    function backToRow() {
        if (!root.onRow || root.sheetShown)
            return;
        list.forceLayout();
        const it = list.itemAtIndex(root.sel);
        if (it && it.button && !it.button.activeFocus)
            it.button.forceActiveFocus();
    }
    Connections {
        target: field.input
        function onActiveFocusChanged() {
            if (field.input.activeFocus)
                root.onRow = false;
        }
    }

    function selectable(i) {
        const r = root.rows ? root.rows[i] : undefined;
        return r !== undefined && (r.kind === "app" || r.kind === "pkg" || r.kind === "plain" || r.kind === "switch" || r.kind === "mine");
    }
    // The nearest row that can be chosen from `i`, going `d`; -1 if none.
    function nearest(i, d) {
        if (!root.rows)
            return -1;
        for (let j = Math.max(0, i); j >= 0 && j < root.rows.length; j += d)
            if (root.selectable(j))
                return j;
        for (let j = i - d; j >= 0 && j < root.rows.length; j -= d)
            if (root.selectable(j))
                return j;
        return -1;
    }
    function moveSection(d) {
        const i = root.railIds.indexOf(root.current) + d;
        if (i >= 0 && i < root.railIds.length)
            root.pick(root.railIds[i]);
    }
    function pick(id) {
        root.section = id;
        field.text = "";
        if (id === "mine")
            Installs.loadMine();
    }
    // Opened from Default apps (ADR 0259): the words it was given are
    // searched as the page opens, once.
    function takeWords() {
        if (!Ui.installWords)
            return;
        field.text = Ui.installWords;
        Ui.installWords = "";
    }
    // What a row's button does.
    function act(r) {
        if (!r || Installs.job !== null)
            return;
        if (r.kind === "app") {
            if (r.app.installed)
                Installs.remove(r.app.id);
            else
                Installs.add(r.app.id);
        } else if (r.kind === "pkg" || r.kind === "plain") {
            // Through the sheet (ADR 0258): what comes or leaves with it.
            Installs.ask(r.pkg.name, r.pkg.installed ? "remove" : "add");
        } else if (r.kind === "switch") {
            Installs.multilibOn();
        } else if (r.kind === "mine") {
            if (r.mine.curated)
                Installs.remove(r.mine.curated);
            else
                Installs.ask(r.mine.name, "remove");
        }
    }
    function actionText(r) {
        const busy = Installs.job !== null && Installs.job.id === root.rowId(r);
        if (r.kind === "switch")
            return busy ? "Turning on" : "Turn on";
        if (busy)
            return Installs.job.verb === "add" ? "Installing" : "Removing";
        if (r.kind === "app")
            return r.app.installed ? "Remove" : "Install";
        if (r.kind === "pkg")
            return r.pkg.installed ? "Remove" : "Install";
        if (r.kind === "plain")
            return r.pkg.installed ? "Installed" : "Install";
        return "Remove";
    }
    function rowId(r) {
        return r.kind === "app" ? r.app.id : (r.kind === "pkg" || r.kind === "plain") ? r.pkg.name : r.kind === "switch" ? "multilib" : r.kind === "mine" ? (r.mine.curated || r.mine.name) : "";
    }
    // A tile's letters: the app's own mark, else its first letters.
    function mark(app) {
        if (app.mark)
            return app.mark;
        const w = app.title.split(/\s+/).filter(x => x !== "and" && x !== "");
        return w.length > 1 ? (w[0][0] + w[1][0]).toUpperCase() : app.title.slice(0, 2);
    }
    // A key that types.
    function types(event) {
        return event.text !== "" && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127 && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier));
    }

    // Tab from the page itself walks into its controls (Back, the field,
    // each row's button), Shift+Tab out to the menu's tabs: the window
    // alone would start again from its first control (ADR 0255).
    function walk(event) {
        if ((event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab) || (event.modifiers & (Qt.ControlModifier | Qt.AltModifier)) || root.Window.activeFocusItem !== root)
            return false;
        const next = root.nextItemInFocusChain(event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier));
        if (next)
            next.forceActiveFocus();
        event.accepted = true;
        return true;
    }
    // Up and Down while a row's button has the keys: the keys follow the
    // choice to the next row's button, in this same key press. The list
    // makes the rows coming into view at its next layout (the next frame),
    // so a key pressed before it, as soon as the page opens, would find
    // no row there: lay the list out now.
    function choose(i) {
        if (i < 0)
            return;
        const onButton = root.Window.activeFocusItem?.isRowAction === true;
        root.sel = i;
        list.forceLayout();
        list.positionViewAtIndex(i, ListView.Contain);
        const it = list.itemAtIndex(i);
        if (onButton && it && it.button)
            it.button.forceActiveFocus();
    }
    function keys(event, fromField) {
        Ui.keysShown = true;
        const k = event.key;
        if (!fromField && root.walk(event))
            return;
        // Esc closes the whole menu (ADR 0342); Backspace in an empty
        // search goes back one level.
        if (k === Qt.Key_Escape) {
            Ui.launcherOpen = false;
        } else if (fromField && k === Qt.Key_Backspace && field.text === "") {
            root.back();
        } else if (fromField && (k === Qt.Key_Down || k === Qt.Key_Up)) {
            // From the field the keys go down to the button of the row
            // chosen; Up from the first row's comes back.
            if (k === Qt.Key_Down && root.sel >= 0) {
                list.forceLayout();
                list.positionViewAtIndex(root.sel, ListView.Contain);
                const it = list.itemAtIndex(root.sel);
                if (it && it.button)
                    it.button.forceActiveFocus();
            }
        } else if (k === Qt.Key_Down)
            root.choose(root.nearest(root.sel + 1, 1));
        else if (k === Qt.Key_Up) {
            // Up from the first row: back to the field.
            if (root.sel <= root.nearest(0, 1))
                field.input.forceActiveFocus();
            else
                root.choose(root.nearest(root.sel - 1, -1));
        } else if ((k === Qt.Key_Left || k === Qt.Key_Right) && (!fromField || field.text === "")) {
            const step = k === Qt.Key_Right ? 1 : -1;
            root.moveSection(Ui.rightToLeft ? -step : step);
        } else if (k === Qt.Key_Return || k === Qt.Key_Enter || (!fromField && k === Qt.Key_Space))
            root.act(root.rows[root.sel]);
        else if (!fromField && k === Qt.Key_Backspace && field.text === "")
            root.back();
        else if (!fromField && (root.types(event) || k === Qt.Key_Backspace)) {
            // Typing anywhere on the page goes to the field.
            field.input.forceActiveFocus();
            if (k === Qt.Key_Backspace)
                field.input.remove(Math.max(0, field.text.length - 1), field.text.length);
            else
                field.input.insert(field.input.cursorPosition, event.text);
        } else
            return;
        event.accepted = true;
    }
    Keys.onPressed: event => {
        Ui.key(event);
        root.keys(event, false);
    }
    // The page itself takes the keys (a row's click): the control that had
    // them lets go first, else the scope hands them straight back to it.
    function takeKeys() {
        root.onRow = false;
        const f = root.Window.activeFocusItem;
        if (f && f !== root)
            f.focus = false;
        root.forceActiveFocus();
    }
    function focusField() {
        field.input.forceActiveFocus();
    }

    Component.onCompleted: {
        Installs.search("");
        Installs.dismiss();
        Installs.refresh();
        Installs.loadMine();
        // The package list read once the page is drawn: a file, no
        // program (ADR 0312), for the count in the field and the section.
        Qt.callLater(() => Installs.packagesWanted = true);
        root.takeWords();
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 14

        // Back, the title, the search field.
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            IconButton { name: "chevron-left"; size: 18; label: "Back to the menu"; tabStop: true; onClicked: root.back() }
            Label {
                text: "Install"
                font.pixelSize: Math.round(16 * Appearance.textScale)
                strong: true
            }
            Item {
                Layout.preferredWidth: 6
            }
            // The menu's own pill field, on a smaller scale.
            Rectangle {
                id: pill
                Layout.fillWidth: true
                Layout.preferredHeight: 40
                radius: height / 2
                color: Theme.raised
                border.width: field.input.activeFocus && (Ui.keysShown || root.searching) ? 2 : 0
                border.color: Theme.accent
                Icon {
                    id: lens
                    anchors.left: parent.left
                    anchors.leftMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    name: "search"
                    size: 16
                    color: Theme.muted
                }
                Field {
                    id: field
                    plain: true
                    anchors.left: lens.right
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    placeholder: Installs.packagesCount > 0 ? "Search " + root.grouped(Installs.packagesCount) + " packages" : "Find any app or package"
                    forwardKeys: [keyTap]
                    onTextChanged: {
                        root.sel = 0;
                        root.selKey = "";
                        Installs.search(text);
                    }
                }
                // Sees the field's keys first: the rows' keys, never the
                // text's own (Left and Right move in the words).
                Item {
                    id: keyTap
                    Keys.onPressed: event => {
                        Ui.key(event);
                        root.keys(event, true);
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 370 // six rows, never one cut in half
            spacing: 12

            // The sections, each with how many of its apps are installed,
            // then Installed by you.
            Column {
                Layout.preferredWidth: 184
                Layout.fillHeight: true
                spacing: 2
                opacity: root.searching ? 0.55 : 1
                Behavior on opacity {
                    OpacityAnimator {
                        duration: Theme.motion
                    }
                }
                Repeater {
                    model: root.railIds
                    Item {
                        id: tab
                        required property var modelData
                        required property int index
                        readonly property bool mineTab: modelData === "mine"
                        readonly property bool packagesTab: modelData === "packages"
                        readonly property var info: (mineTab || packagesTab) ? null : Installs.sections.find(s => s.id === modelData)
                        readonly property bool on: modelData === root.current && !root.searching
                        width: 184
                        // Packages after a gap: what the list offers above,
                        // the whole repositories below.
                        height: packagesTab ? 52 : 38
                        Accessible.role: Accessible.PageTab
                        Accessible.name: mineTab ? "Installed by you" : packagesTab ? "Packages" : (info ? info.title : "")
                        Accessible.onPressAction: root.pick(modelData)
                        Rectangle {
                            id: face
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            height: 38
                            radius: Theme.radiusSmall
                            color: tab.on ? Theme.raised : (tabMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                            Behavior on color {
                                ColorAnimation {
                                    duration: Theme.motion / 2
                                }
                            }
                            // A thin line between the sections and what is yours.
                            Rectangle {
                                visible: tab.mineTab
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 10
                                anchors.rightMargin: 10
                                anchors.bottom: parent.top
                                height: 1
                                color: Theme.border
                                opacity: 0.7
                            }
                            Icon {
                                id: tabIcon
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                name: tab.mineTab ? "check" : tab.packagesTab ? "package" : (tab.info ? tab.info.icon : "")
                                size: 18
                                color: tab.on ? Theme.accent : Theme.subtext
                            }
                            Label {
                                horizontalAlignment: Text.AlignLeft
                                anchors.left: tabIcon.right
                                anchors.leftMargin: 10
                                anchors.right: tabCount.left
                                anchors.rightMargin: 6
                                anchors.verticalCenter: parent.verticalCenter
                                text: tab.mineTab ? "Installed by you" : tab.packagesTab ? "Packages" : (tab.info ? tab.info.title : "")
                                strong: tab.on
                            }
                            Label {
                                id: tabCount
                                anchors.right: parent.right
                                anchors.rightMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                readonly property int n: tab.mineTab ? Installs.mine.length : tab.packagesTab ? 0 : Installs.count(tab.modelData)
                                visible: n > 0
                                text: String(n)
                                small: true
                                color: Theme.muted
                                font.features: {
                                    "tnum": 1
                                }
                            }
                            MouseArea {
                                id: tabMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                onClicked: {
                                    root.pick(tab.modelData);
                                    root.takeKeys();
                                }
                            }
                        }
                    }
                }
            }

            // The rows, and the sheet over them while a package is asked
            // about.
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ListView {
                    id: list
                    anchors.fill: parent
                    clip: true
                    spacing: 2
                    model: root.rows
                    // Built as they come into view, a few kept beyond.
                    cacheBuffer: 120
                    reuseItems: true
                    boundsBehavior: Flickable.StopAtBounds
                    // Up and Down from a row's button are the page's
                    // (choose), never the list's own.
                    keyNavigationEnabled: false
                    opacity: root.sheetShown ? 0.25 : 1
                    Behavior on opacity {
                        OpacityAnimator {
                            duration: Theme.motion
                        }
                    }
                    delegate: Item {
                        id: row
                        required property var modelData
                        required property int index
                        readonly property bool chosen: index === root.sel
                        readonly property Item button: body.item ? body.item.button : null
                        width: ListView.view.width
                        // One height for every row of a kind: a package row
                        // is one line (ADR 0362), the list's apps two.
                        readonly property bool oneLine: modelData.kind === "plain" || modelData.kind === "switch"
                        height: oneLine ? 48 : 60
                        Loader {
                            id: body
                            anchors.fill: parent
                            sourceComponent: row.modelData.kind === "head" ? headRow : row.modelData.kind === "note" ? noteRow : row.oneLine ? plainRow : itemRow
                        }
                        Component {
                            id: headRow
                            Item {
                                readonly property Item button: null
                                Label {
                                    anchors.left: parent.left
                                    anchors.leftMargin: 10
                                    anchors.bottom: parent.bottom
                                    anchors.bottomMargin: 8
                                    text: row.modelData.text
                                    strong: true
                                    color: Theme.subtext
                                }
                            }
                        }
                        Component {
                            id: noteRow
                            Item {
                                readonly property Item button: null
                                Label {
                                    horizontalAlignment: Text.AlignLeft
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: row.modelData.text
                                    color: Theme.muted
                                    font.features: {
                                        "tnum": 1
                                    }
                                }
                            }
                        }
                        // A package (ADR 0362), or the 32-bit packages
                        // switch: the one glyph on its neutral tile, the
                        // name, the state. The row lit is a soft fill.
                        Component {
                            id: plainRow
                            Rectangle {
                                id: plain
                                readonly property var r: row.modelData
                                readonly property bool isSwitch: r.kind === "switch"
                                readonly property bool installed: !isSwitch && r.pkg.installed
                                readonly property bool busy: Installs.job !== null && Installs.job.id === root.rowId(r)
                                readonly property Item button: plainAction
                                radius: Theme.radiusSmall
                                color: row.chosen ? Theme.raised : (plainMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                                Behavior on color {
                                    ColorAnimation {
                                        duration: Theme.motion / 2
                                    }
                                }
                                Accessible.role: Accessible.ListItem
                                Accessible.name: plainName.text + (plain.installed ? ", installed" : "")
                                MouseArea {
                                    id: plainMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: {
                                        root.sel = row.index;
                                        root.takeKeys();
                                    }
                                }
                                Rectangle {
                                    id: plainTile
                                    anchors.left: parent.left
                                    anchors.leftMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 34
                                    height: 34
                                    radius: Theme.radiusSmall
                                    color: row.chosen ? Theme.glassHover : Theme.raised
                                    Icon {
                                        anchors.centerIn: parent
                                        name: plain.isSwitch ? "layers" : "package"
                                        size: 19
                                        color: Theme.text
                                        opacity: 0.85
                                    }
                                }
                                Label {
                                    id: plainName
                                    horizontalAlignment: Text.AlignLeft
                                    anchors.left: plainTile.right
                                    anchors.leftMargin: 12
                                    anchors.right: plainAction.left
                                    anchors.rightMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: plain.isSwitch ? "32-bit packages" : plain.r.pkg.name
                                    font.pixelSize: Math.round(15 * Appearance.textScale)
                                }
                                Button {
                                    id: plainAction
                                    width: 112
                                    anchors.right: parent.right
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: root.actionText(plain.r)
                                    icon: plain.installed && !plain.busy ? "check" : ""
                                    enabled: Installs.job === null
                                    opacity: enabled || plain.busy ? 1 : 0.5
                                    readonly property bool isRowAction: true
                                    readonly property int index: row.index
                                    onActiveFocusChanged: if (activeFocus) {
                                        root.sel = row.index;
                                        root.onRow = true;
                                    }
                                    onClicked: {
                                        root.sel = row.index;
                                        root.act(plain.r);
                                    }
                                }
                            }
                        }
                        Component {
                            id: itemRow
                            Rectangle {
                                id: face
                                readonly property var r: row.modelData
                                readonly property bool installed: r.kind === "app" ? r.app.installed : r.kind === "pkg" ? r.pkg.installed : true
                                readonly property bool busy: Installs.job !== null && Installs.job.id === root.rowId(r)
                                readonly property Item button: action
                                readonly property bool graphical: r.kind === "pkg" ? r.pkg.app : r.kind === "mine" ? r.mine.app : true
                                radius: Theme.radiusSmall
                                color: row.chosen ? Theme.raised : (faceMouse.containsMouse && !Ui.keysShown) ? Theme.glassHover : "transparent"
                                Behavior on color {
                                    ColorAnimation {
                                        duration: Theme.motion / 2
                                    }
                                }
                                Accessible.role: Accessible.ListItem
                                Accessible.name: face.title.text + ", " + face.about + (face.installed ? ", installed" : "")
                                readonly property string about: r.kind === "app" ? r.app.about : r.kind === "pkg" ? r.pkg.about : r.mine.about
                                readonly property alias title: titleText

                                // The keyboard's ring on the row chosen, while
                                // the page itself has the keys (a button keeps
                                // its own).
                                Rectangle {
                                    anchors.fill: parent
                                    radius: parent.radius
                                    color: "transparent"
                                    border.color: Theme.accent
                                    border.width: 2
                                    visible: row.chosen && Ui.keysShown && root.Window.activeFocusItem === root
                                }
                                MouseArea {
                                    id: faceMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: {
                                        root.sel = row.index;
                                        root.takeKeys();
                                    }
                                }

                                // Its tile: the list's apps their letters,
                                // a package what kind it is.
                                Rectangle {
                                    id: tile
                                    anchors.left: parent.left
                                    anchors.leftMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 38
                                    height: 38
                                    radius: Theme.radiusSmall
                                    color: face.installed ? Theme.accentSoft : Theme.raised
                                    border.color: row.chosen ? Theme.border : "transparent"
                                    border.width: Theme.borderWidth
                                    Text {
                                        anchors.centerIn: parent
                                        visible: face.r.kind === "app"
                                        text: face.r.kind === "app" ? root.mark(face.r.app) : ""
                                        color: face.installed ? Theme.accent : Theme.text
                                        font.family: Theme.font
                                        font.pixelSize: text.length > 2 ? 12 : 15
                                        font.weight: Font.DemiBold
                                    }
                                    Icon {
                                        anchors.centerIn: parent
                                        visible: face.r.kind !== "app"
                                        name: face.graphical ? "app-window" : "terminal"
                                        size: 18
                                        color: face.installed ? Theme.accent : Theme.subtext
                                    }
                                }

                                Column {
                                    anchors.left: tile.right
                                    anchors.leftMargin: 12
                                    anchors.right: action.left
                                    anchors.rightMargin: 12
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 3
                                    Label {
                                        id: titleText
                                        horizontalAlignment: Text.AlignLeft
                                        width: parent.width
                                        text: face.r.kind === "app" ? face.r.app.title : face.r.kind === "pkg" ? face.r.pkg.name : face.r.mine.title
                                        font.pixelSize: Math.round(15 * Appearance.textScale)
                                        strong: true
                                    }
                                    Label {
                                        horizontalAlignment: Text.AlignLeft
                                        width: parent.width
                                        text: {
                                            const r = face.r;
                                            const parts = [];
                                            if (r.kind === "pkg")
                                                parts.push(r.pkg.repo);
                                            if (face.installed)
                                                parts.push(r.kind === "mine" && r.mine.size !== "" ? r.mine.size : "Installed");
                                            else {
                                                const s = r.kind === "app" ? r.app.size : r.pkg.size;
                                                if (s !== "")
                                                    parts.push(s);
                                            }
                                            parts.push(face.about);
                                            return parts.join(" \u00b7 ");
                                        }
                                        small: true
                                        color: Theme.muted
                                        font.features: {
                                            "tnum": 1
                                        }
                                    }
                                }

                                // One button: Install, Remove, or the work going on.
                                Button {
                                    id: action
                                    width: 104
                                    anchors.right: parent.right
                                    anchors.rightMargin: 10
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: root.actionText(face.r)
                                    // The accent only on the row chosen, so a
                                    // list of buttons never shouts.
                                    primary: row.chosen && !face.installed && !face.busy
                                    icon: face.busy || face.installed ? "" : "plus"
                                    enabled: Installs.job === null
                                    opacity: enabled || face.busy ? 1 : 0.5
                                    readonly property bool isRowAction: true
                                    readonly property int index: row.index
                                    onActiveFocusChanged: if (activeFocus) {
                                        root.sel = row.index;
                                        root.onRow = true;
                                    }
                                    onClicked: {
                                        root.sel = row.index;
                                        root.act(face.r);
                                    }
                                }
                            }
                        }
                    }

                    Label {
                        anchors.centerIn: parent
                        visible: root.rows.length === 0
                        text: Installs.loaded ? "Nothing here yet" : "Reading the list"
                        color: Theme.muted
                    }
                }

                // Before a package goes in or out: what comes with it or
                // leaves with it, then the person's word.
                FocusScope {
                    id: sheet
                    anchors.fill: parent
                    visible: root.sheetShown
                    readonly property var i: Installs.info
                    readonly property bool adding: Installs.askVerb === "add"
                    // Why the change cannot go ahead now, "" when it can.
                    readonly property string stop: !i ? "" : i.failed ? (i.why ? i.why : "What it brings could not be read; try again in a moment") : i.busy ? i.busy : adding && !i.online ? "You are offline: installing needs the internet" : !adding && !i.removable ? i.why : ""
                    readonly property bool can: i !== null && stop === ""
                    // The facts as [name, value] and the packages that come
                    // or leave with it; `split`: the facts above the names.
                    readonly property var facts: {
                        if (!i)
                            return [["", "Reading what it brings"]];
                        if (i.failed)
                            return [];
                        const out = [["From", (i.repo || "installed") + " \u00b7 " + i.version]];
                        if (adding) {
                            const n = i.brings.length;
                            out.push(["Comes with", n === 0 ? "nothing else" : n === 1 ? "1 more package" : n + " more packages"]);
                            out.push(["Download", i.download || "\u2014"]);
                            out.push(["On disk", i.disk || "\u2014"]);
                        } else if (i.removable) {
                            const n = i.takes.length;
                            out.push(["Leaves with it", n === 0 ? "nothing else" : n === 1 ? "1 package only it used" : n + " packages only it used"]);
                            out.push(["Frees", i.frees || "\u2014"]);
                        }
                        return out;
                    }
                    readonly property int split: Math.min(2, facts.length)
                    readonly property string names: !i || i.failed ? "" : adding ? (i.brings || []).join(", ") : i.removable ? (i.takes || []).join(", ") : ""
                    // Shown: the keys on Cancel until it can go ahead, then
                    // on Install or Remove; gone: back to the row.
                    property bool wasShown: false
                    onVisibleChanged: {
                        if (visible) {
                            sheet.wasShown = true;
                            (sheet.can ? yes : no).forceActiveFocus();
                        } else if (sheet.wasShown) {
                            sheet.wasShown = false;
                            Qt.callLater(root.refocus);
                        }
                    }
                    onCanChanged: {
                        if (can && visible && no.activeFocus)
                            yes.forceActiveFocus();
                    }
                    Keys.onPressed: event => {
                        Ui.key(event);
                        Ui.keysShown = true;
                        if (event.key === Qt.Key_Escape) {
                            root.closeSheet();
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (sheet.can)
                                Installs.confirm();
                        } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                            (no.activeFocus ? yes : no).forceActiveFocus();
                            if (!yes.enabled)
                                no.forceActiveFocus();
                        } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up || event.key === Qt.Key_PageDown || event.key === Qt.Key_PageUp || event.key === Qt.Key_Home || event.key === Qt.Key_End) {
                            // The keys read the names; they never reach
                            // the rows under the sheet.
                            const end = Math.max(0, namesPart.contentHeight - namesPart.height);
                            const line = Math.round(18 * Appearance.textScale);
                            const step = event.key === Qt.Key_Down ? line : event.key === Qt.Key_Up ? -line : event.key === Qt.Key_PageDown ? namesPart.height : event.key === Qt.Key_PageUp ? -namesPart.height : event.key === Qt.Key_End ? end : -end;
                            namesPart.contentY = Math.max(0, Math.min(end, namesPart.contentY + step));
                        } else
                            return;
                        event.accepted = true;
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.radiusSmall
                        color: Theme.raised
                        MouseArea {
                            anchors.fill: parent
                        }
                    }
                    Column {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 24
                        spacing: 10
                        Label {
                            horizontalAlignment: Text.AlignLeft
                            width: parent.width
                            text: (sheet.adding ? "Install " : "Remove ") + Installs.asking + "?"
                            font.pixelSize: Math.round(20 * Appearance.textScale)
                            strong: true
                        }
                        Label {
                            horizontalAlignment: Text.AlignLeft
                            width: parent.width
                            text: sheet.i && sheet.i.about ? sheet.i.about : " "
                            color: Theme.subtext
                        }
                        Item {
                            width: 1
                            height: 6
                        }
                        // The facts, a name and a value a line, figures
                        // in columns; the packages that come or leave, by
                        // name, wrapped in a part of their own that
                        // scrolls when they are many.
                        Repeater {
                            model: sheet.facts.slice(0, sheet.split)
                            delegate: fact
                        }
                        Flickable {
                            id: namesPart
                            objectName: "sheetNames"
                            x: 132
                            width: sheet.width - 48 - 132
                            height: Math.min(contentHeight, 100)
                            visible: sheet.names !== ""
                            contentHeight: namesText.implicitHeight
                            interactive: contentHeight > height
                            boundsBehavior: Flickable.StopAtBounds
                            clip: true
                            Label {
                                id: namesText
                                objectName: "sheetNamesText"
                                horizontalAlignment: Text.AlignLeft
                                width: namesPart.width
                                text: sheet.names
                                color: Theme.muted
                                small: true
                                wrapMode: Text.WordWrap
                                elide: Text.ElideNone
                            }
                        }
                        Repeater {
                            model: sheet.facts.slice(sheet.split)
                            delegate: fact
                        }
                        Component {
                            id: fact
                            Row {
                                required property var modelData
                                spacing: 12
                                Label {
                                    width: 120
                                    text: modelData[0]
                                    color: Theme.muted
                                }
                                Label {
                                    horizontalAlignment: Text.AlignLeft
                                    width: sheet.width - 48 - 132
                                    text: modelData[1]
                                    color: modelData[0] === "" ? Theme.muted : Theme.text
                                    font.features: {
                                        "tnum": 1
                                    }
                                }
                            }
                        }
                        Item {
                            width: 1
                            height: 4
                        }
                        Row {
                            visible: sheet.stop !== ""
                            width: parent.width
                            spacing: 8
                            Icon {
                                name: "info"
                                size: 16
                                color: Theme.accent
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Label {
                                horizontalAlignment: Text.AlignLeft
                                width: parent.width - 24
                                objectName: "sheetStop"
                                text: sheet.stop
                                color: Theme.text
                                wrapMode: Text.WordWrap
                                elide: Text.ElideNone
                            }
                        }
                    }
                    Row {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        anchors.margins: 24
                        spacing: 10
                        Button {
                            id: no
                            text: "Cancel"
                            onClicked: root.closeSheet()
                        }
                        Button {
                            id: yes
                            text: sheet.adding ? "Install" : "Remove"
                            primary: sheet.adding
                            danger: !sheet.adding
                            enabled: sheet.can
                            opacity: enabled ? 1 : 0.45
                            onClicked: if (sheet.can)
                                Installs.confirm()
                        }
                    }
                }
            }
        }

        // The job: a line that moves while it runs, its own words, then how
        // it ended.
        Item {
            Layout.fillWidth: true
            implicitHeight: 34
            visible: Installs.job !== null || Installs.done !== ""
            Rectangle {
                id: track
                width: parent.width
                height: 2
                color: Theme.raised
                visible: Installs.job !== null
                clip: true
                Rectangle {
                    id: runner
                    width: parent.width * 0.28
                    height: 2
                    color: Theme.accent
                    x: Theme.reducedMotion ? (parent.width - width) / 2 : 0
                    // On the render thread, never script per frame.
                    XAnimator on x {
                        running: Installs.job !== null && !Theme.reducedMotion
                        loops: Animation.Infinite
                        from: -runner.width
                        to: track.width
                        duration: 1400
                        easing.type: Easing.InOutQuad
                    }
                }
            }
            Icon {
                id: endIcon
                y: 10
                anchors.left: parent.left
                visible: Installs.job === null
                name: Installs.failed ? "x" : "check"
                size: 16
                color: Installs.failed ? Theme.danger : Theme.success
            }
            Label {
                y: 10
                horizontalAlignment: Text.AlignLeft
                anchors.left: Installs.job === null ? endIcon.right : parent.left
                anchors.leftMargin: Installs.job === null ? 8 : 0
                anchors.right: stopButton.visible ? stopButton.left : parent.right
                anchors.rightMargin: 8
                text: Installs.job !== null ? Installs.line : Installs.done
                small: true
                color: Installs.job !== null ? Theme.subtext : Installs.failed ? Theme.danger : Theme.text
            }
            // Only while the password is asked: nothing has changed yet.
            Button {
                id: stopButton
                anchors.right: parent.right
                y: 2
                implicitHeight: 30
                visible: Installs.cancellable
                text: "Call off"
                onClicked: Installs.cancel()
            }
        }
    }

    // The sheet called off: the keys back to the row it came from.
    function closeSheet() {
        Installs.dismiss();
        root.refocus();
    }
    function refocus() {
        // Only while the keys are on the page (never taken from the strip).
        const f = root.Window.activeFocusItem;
        let mine = f === null;
        for (let p = f; p && !mine; p = p.parent)
            mine = p === root;
        if (root.sheetShown || !mine)
            return;
        const it = list.itemAtIndex(root.sel);
        if (it && it.button)
            it.button.forceActiveFocus();
        else
            root.takeKeys();
    }
}
