import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import qs.services
import qs.components
import "../services/MenuText.js" as MenuText

// The Simurvan menu (ADR 0188, grouped since ADR 0195, rebuilt in ADR 0217):
// SUPER+Space, or the bar's saffron square. One wide card that rises into
// the light. At rest: the apps you use most as a row of large icons
// (Alt+1 to Alt+6 opens one), then the nine groups (Install since ADR 0234), each a large name
// and a chevron, no word beside it and no line under it. Enter or Right opens a group,
// Left, Backspace or the back chip goes back. Apps opens as a grid of
// icons. Typing searches everything at once: the results fall into
// sections (Apps, Settings, Switches, Tools, System), the letters that
// matched are lit, and a sum (2+3*4, 15% of 80) is answered on the first
// row, Enter copies it. Up/Down (or Ctrl+J/K, Tab) move, Esc clears the
// words, then goes back, then closes. It is a layer of the shell, so it
// opens with no new process; fuzzel stays the fallback when the shell is
// not running (keys.lua).
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.launcherOpen && onThisScreen

    visible: open
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    WlrLayershell.namespace: "simurvan-menu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    // What the list shows: rows, with section headers while searching.
    property var results: []
    property int current: 0
    // The open group ("" at the top).
    property string group: ""
    readonly property string groupTitle: {
        const g = Menu.groups.find(x => x[0] === win.group);
        return g ? g[1] : "";
    }
    readonly property string query: field.text
    readonly property bool searching: query.trim() !== ""
    readonly property bool atRest: group === "" && !searching
    // Apps is a grid of icons when nothing is typed.
    readonly property bool appGrid: group === "apps" && !searching
    // A sum typed in, answered on the first row.
    readonly property var sum: searching ? MenuText.calc(query) : null
    // The apps used most, for the row at the top.
    readonly property var frequent: MenuText.frequent(Menu.items.filter(it => it.kind === "App"), Menu.used, Math.floor(Date.now() / 1000), 6)

    // Read from the field itself: this runs from the field's own change,
    // before the bindings above have caught up.
    function refresh() {
        let rows;
        const text = field.text;
        if (text.trim() !== "") {
            rows = MenuText.sectioned(Menu.search(text));
            const v = MenuText.calc(text);
            if (v !== null)
                rows = [
                    {
                        id: "calc",
                        kind: "Calc",
                        title: MenuText.calcText(v),
                        icon: "calculator"
                    }
                ].concat(rows);
        } else {
            rows = win.group === "" ? Menu.groupItems() : Menu.inGroup(win.group);
        }
        win.results = rows;
        win.current = MenuText.firstRow(rows);
        list.positionViewAtBeginning();
        grid.positionViewAtBeginning();
    }
    function enter(it) {
        if (!it || it.kind === "Header")
            return;
        if (it.kind === "Group") {
            list.dir = 1;
            win.group = it.id.slice(6);
            field.text = "";
            win.refresh();
            list.wave++;
        } else if (it.kind === "Calc") {
            Quickshell.execDetached(["wl-copy", "--", MenuText.calcCopy(MenuText.calc(field.text))]);
            Ui.launcherOpen = false;
        } else
            Menu.open(it);
    }
    function up() {
        if (win.group === "")
            return false;
        const was = "group:" + win.group;
        list.dir = -1;
        win.group = "";
        field.text = "";
        win.refresh();
        list.wave++;
        win.current = Math.max(0, win.results.findIndex(x => x.id === was));
        return true;
    }
    // The live word beside an entry inside a group.
    function hint(id) {
        switch (id) {
        case "panel:wifi":
            return Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : "Off";
        case "panel:battery":
            return Status.battery ? Status.battery.percent + "%" : "";
        case "panel:display":
            return Status.brightness !== null ? Status.brightness + "%" : "";
        case "toggle:dnd":
            return Status.dnd ? "On" : "Off";
        case "toggle:night":
            return Status.nightLight ? "On" : "Off";
        case "menu:appearance":
            return win.hint("group:style");
        case "menu:keyboard":
            return Keyboard.currentShort;
        default:
            return "";
        }
    }
    // The IPC's `menu <group>` while the menu is open: the same move as Enter.
    Connections {
        target: Ui
        function onMenuGroupChanged() {
            if (!win.open || Ui.menuGroup === win.group)
                return;
            list.dir = Ui.menuGroup === "" ? -1 : 1;
            win.group = Ui.menuGroup;
            field.text = "";
            win.refresh();
            list.wave++;
        }
    }
    onOpenChanged: if (open) {
        list.dir = 1;
        win.group = Ui.menuGroup;
        field.text = "";
        refresh();
        // A page the menu opens on (Appearance, Keyboard) keeps the keys.
        Qt.callLater(() => {
            if (Ui.menuPage === "")
                field.input.forceActiveFocus();
        });
    }

    // The scene (ADR 0195): the desktop dims, darker toward the edges, as
    // a room does when the lights go down; the card rises into the light.
    // 180 ms in all, nothing with reduced motion. It starts part of the way
    // in, so the very first frame after the key already shows the menu.
    property real shown: 0
    NumberAnimation {
        id: reveal
        target: win
        property: "shown"
        from: 0.45
        to: 1
        duration: 180
        easing.type: Easing.OutCubic
    }
    onVisibleChanged: {
        if (!visible) {
            reveal.stop();
            shown = 0;
        } else if (Theme.reducedMotion)
            shown = 1;
        else
            reveal.restart();
    }
    Rectangle {
        anchors.fill: parent
        opacity: win.shown
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, 0.5)
        MouseArea {
            anchors.fill: parent
            onClicked: Ui.launcherOpen = false
        }
    }
    Rectangle {
        anchors.fill: parent
        opacity: win.shown * 0.9
        gradient: Gradient {
            GradientStop {
                position: 0.0
                color: Qt.rgba(0, 0, 0, Theme.dark ? 0.55 : 0.18)
            }
            GradientStop {
                position: 0.3
                color: "transparent"
            }
            GradientStop {
                position: 0.7
                color: "transparent"
            }
            GradientStop {
                position: 1.0
                color: Qt.rgba(0, 0, 0, Theme.dark ? 0.55 : 0.18)
            }
        }
    }

    Card {
        id: card
        frame: true
        // One width for every view, so the card never jumps sideways while
        // you move through it (ADR 0217); Appearance and Install keep their
        // own (ADR 0234: room for each app's line).
        width: Ui.menuPage === "appearance" ? Math.min(640, win.width - 48) : Ui.menuPage.startsWith("install") ? Math.min(760, win.width - 48) : Math.min(620, win.width - 48)
        height: col.implicitHeight + 28
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(win.height * 0.14 + (1 - win.shown) * 18)
        opacity: win.shown
        Behavior on height {
            NumberAnimation {
                duration: Theme.reducedMotion ? 0 : 180
                easing.type: Easing.OutCubic
            }
        }
        Behavior on width {
            NumberAnimation {
                duration: Theme.reducedMotion ? 0 : 180
                easing.type: Easing.OutCubic
            }
        }
        MouseArea {
            anchors.fill: parent
        }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 14
            spacing: 12

            // Appearance, in the menu's own card (ADR 0195).
            // Built only while it is open.
            Loader {
                id: appearance
                Layout.fillWidth: true
                active: Ui.menuPage === "appearance"
                visible: active
                sourceComponent: AppearanceView {
                    focus: true
                    onBack: {
                        Ui.menuPage = "";
                        field.input.forceActiveFocus();
                    }
                    Keys.onEscapePressed: back()
                    Component.onCompleted: forceActiveFocus()
                }
            }

            // Keyboard, in the menu's own card as Appearance is (ADR 0227).
            // Built only while it is open, on the screen the menu is on.
            Loader {
                id: keyboardView
                Layout.fillWidth: true
                active: Ui.menuPage === "keyboard" && win.onThisScreen
                visible: active
                sourceComponent: KeyboardView {
                    focus: true
                    onBack: {
                        Ui.menuPage = "";
                        field.input.forceActiveFocus();
                    }
                }
            }

            // Install, in the menu's own card (ADR 0234): "install:SECTION"
            // opens it on that section. Built only while it is open.
            Loader {
                id: installView
                Layout.fillWidth: true
                active: Ui.menuPage.startsWith("install") && win.onThisScreen
                visible: active
                sourceComponent: InstallView {
                    focus: true
                    section: Ui.menuPage.indexOf(":") > 0 ? Ui.menuPage.slice(Ui.menuPage.indexOf(":") + 1) : ""
                    onBack: {
                        Ui.menuPage = "";
                        field.input.forceActiveFocus();
                    }
                    Component.onCompleted: forceActiveFocus()
                }
            }

            // The field: where you are, the words, how many match.
            Item {
                id: head
                visible: Ui.menuPage === ""
                Layout.fillWidth: true
                implicitHeight: 52
                // At the top a saffron search mark; inside a group a chip
                // with the way back and the group's name.
                Item {
                    id: lead
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: win.group === "" ? 36 : chip.implicitWidth + 4
                    height: 36
                    Icon {
                        anchors.centerIn: parent
                        visible: win.group === ""
                        name: "search"
                        size: 20
                        color: Theme.accent
                    }
                    Rectangle {
                        id: chip
                        visible: win.group !== ""
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        implicitWidth: chipRow.implicitWidth + 20
                        height: 32
                        radius: Theme.radiusControl
                        color: chipMouse.containsMouse ? Theme.raised : Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.6)
                        Row {
                            id: chipRow
                            anchors.centerIn: parent
                            spacing: 6
                            Icon {
                                anchors.verticalCenter: parent.verticalCenter
                                name: "chevron-left"
                                size: 14
                                color: Theme.accent
                            }
                            Label {
                                anchors.verticalCenter: parent.verticalCenter
                                text: win.groupTitle
                                font.pixelSize: 14
                                font.weight: Font.DemiBold
                                color: Theme.accent
                            }
                        }
                        MouseArea {
                            id: chipMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                win.up();
                                field.input.forceActiveFocus();
                            }
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: "Back from " + win.groupTitle
                    }
                }
                Field {
                    id: field
                    anchors.left: lead.right
                    anchors.leftMargin: 6
                    anchors.right: count.left
                    anchors.verticalCenter: parent.verticalCenter
                    placeholder: win.group === "" ? "Search apps, settings and actions" : "Search " + win.groupTitle
                    plain: true
                    forwardKeys: [keys]
                    onTextChanged: {
                        list.dir = 0;
                        win.refresh();
                    }
                    onAccepted: win.enter(win.results[win.current])
                }
                Label {
                    id: count
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    // How many matched, not counting the section headers; nothing
                    // at rest (ADR 0217).
                    readonly property int found: win.results.filter(r => r.kind !== "Header" && r.kind !== "Calc").length
                    text: win.searching && !(found === 0 && win.results.length > 0) ? String(found) : ""
                    font.family: Theme.fontMono
                    small: true
                    color: Theme.muted
                }
                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: Theme.border
                }
            }

            Item {
                id: keys
                Keys.onPressed: event => {
                    const rows = win.results;
                    const n = rows.length;
                    const ctrl = event.modifiers & Qt.ControlModifier;
                    const alt = event.modifiers & Qt.AltModifier;
                    const empty = field.text === "";
                    const k = event.key;
                    // Alt+1 to Alt+6: the apps used most, at the top.
                    if (alt && win.atRest && k >= Qt.Key_1 && k <= Qt.Key_6) {
                        const it = win.frequent[k - Qt.Key_1];
                        if (!it)
                            return;
                        win.enter(it);
                        event.accepted = true;
                        return;
                    }
                    if (k === Qt.Key_Escape) {
                        if (!empty)
                            field.text = "";
                        else if (!win.up())
                            Ui.launcherOpen = false;
                        event.accepted = true;
                        return;
                    }
                    // The apps grid: arrows move in two directions; Left from
                    // the first column goes back.
                    if (win.appGrid) {
                        const cols = grid.columns;
                        const key = k === Qt.Key_Left ? "left" : k === Qt.Key_Right ? "right" : k === Qt.Key_Up ? "up" : k === Qt.Key_Down ? "down" : "";
                        if (key !== "") {
                            const to = MenuText.gridMove(win.current, n, cols, key);
                            if (to < 0)
                                win.up();
                            else
                                win.current = to;
                        } else if (k === Qt.Key_Backspace) {
                            win.up();
                        } else if (k === Qt.Key_Tab || (ctrl && k === Qt.Key_J))
                            win.current = Math.min(n - 1, win.current + 1);
                        else if (k === Qt.Key_Backtab || (ctrl && k === Qt.Key_K))
                            win.current = Math.max(0, win.current - 1);
                        else
                            return;
                        grid.positionViewAtIndex(win.current, GridView.Contain);
                        event.accepted = true;
                        return;
                    }
                    if (empty && (k === Qt.Key_Left || k === Qt.Key_Backspace)) {
                        if (!win.up())
                            return;
                    } else if (empty && k === Qt.Key_Right) {
                        const it = rows[win.current];
                        if (it && it.kind === "Group")
                            win.enter(it);
                        else
                            return;
                    } else if (k === Qt.Key_Down || (ctrl && k === Qt.Key_J) || k === Qt.Key_Tab)
                        win.current = MenuText.nextRow(rows, win.current, 1);
                    else if (k === Qt.Key_Up || (ctrl && k === Qt.Key_K) || k === Qt.Key_Backtab)
                        win.current = MenuText.nextRow(rows, win.current, -1);
                    else if (k === Qt.Key_PageDown) {
                        let to = win.current;
                        for (let s = 0; s < 8; s++)
                            to = MenuText.nextRow(rows, to, 1);
                        win.current = to;
                    } else if (k === Qt.Key_PageUp) {
                        let to = win.current;
                        for (let s = 0; s < 8; s++)
                            to = MenuText.nextRow(rows, to, -1);
                        win.current = to;
                    } else
                        return;
                    list.positionViewAtIndex(win.current, ListView.Contain);
                    event.accepted = true;
                }
            }

            // At rest: the apps used most, as large icons.
            Row {
                id: strip
                visible: Ui.menuPage === "" && win.atRest && win.frequent.length > 0
                Layout.fillWidth: true
                spacing: 4
                readonly property real tileW: Math.floor((col.width - spacing * 5) / 6)
                Repeater {
                    model: win.frequent
                    Rectangle {
                        id: tile
                        required property var modelData
                        required property int index
                        width: strip.tileW
                        height: 86
                        radius: Theme.radiusControl
                        color: tileMouse.containsMouse ? Theme.raised : "transparent"
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData.title + ", Alt " + (index + 1)
                        IconImage {
                            id: tileIcon
                            anchors.horizontalCenter: parent.horizontalCenter
                            y: 10
                            implicitSize: 40
                            source: Quickshell.iconPath(tile.modelData.icon, "application-x-executable")
                        }
                        Label {
                            anchors.top: tileIcon.bottom
                            anchors.topMargin: 8
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: parent.width - 8
                            horizontalAlignment: Text.AlignHCenter
                            text: tile.modelData.title
                            font.pixelSize: 12
                            elide: Text.ElideRight
                            color: Theme.subtext
                        }
                        // Alt+N, quiet in the corner.
                        Label {
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.margins: 6
                            visible: Ui.keysShown
                            text: String(tile.index + 1)
                            font.family: Theme.fontMono
                            font.pixelSize: 10
                            color: Theme.muted
                        }
                        MouseArea {
                            id: tileMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.enter(tile.modelData)
                        }
                    }
                }
            }

            // Apps: a grid of icons, A to Z.
            GridView {
                id: grid
                visible: Ui.menuPage === "" && win.appGrid
                Layout.fillWidth: true
                readonly property int columns: 6
                cellWidth: Math.floor(width / columns)
                cellHeight: 100
                Layout.preferredHeight: Math.min(Math.ceil(win.results.length / columns), 4) * cellHeight
                clip: true
                model: win.appGrid ? win.results : []
                currentIndex: win.current
                boundsBehavior: Flickable.StopAtBounds
                highlightMoveDuration: Theme.reducedMotion ? 0 : 120
                highlightFollowsCurrentItem: true
                highlight: Rectangle {
                    color: Theme.raised
                    radius: Theme.radiusControl
                }
                delegate: Item {
                    id: app
                    required property var modelData
                    required property int index
                    readonly property bool sel: index === win.current
                    width: grid.cellWidth
                    height: grid.cellHeight
                    Accessible.role: Accessible.ListItem
                    Accessible.name: modelData.title + ", App"
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: 2
                        radius: Theme.radiusControl
                        color: !app.sel && appMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                    }
                    IconImage {
                        id: appIcon
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 14
                        implicitSize: 40
                        source: Quickshell.iconPath(app.modelData.icon, "application-x-executable")
                    }
                    Label {
                        anchors.top: appIcon.bottom
                        anchors.topMargin: 8
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: parent.width - 12
                        horizontalAlignment: Text.AlignHCenter
                        text: app.modelData.title
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        color: app.sel ? Theme.accent : Theme.text
                    }
                    MouseArea {
                        id: appMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: win.enter(app.modelData)
                    }
                }
            }

            ListView {
                id: list
                visible: Ui.menuPage === "" && !win.appGrid
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(contentHeight, 470)
                clip: true
                model: win.appGrid ? [] : win.results
                currentIndex: win.current
                boundsBehavior: Flickable.StopAtBounds
                // One light glides from row to row instead of rows switching on.
                highlightMoveDuration: Theme.reducedMotion ? 0 : 120
                highlightMoveVelocity: -1
                highlightResizeDuration: 0
                highlightResizeVelocity: -1
                highlightFollowsCurrentItem: true
                highlight: Rectangle {
                    color: Theme.raised
                    radius: Theme.radiusControl
                }
                // A group opens like a camera moving in: the rows come from the
                // side they lead to, one after another.
                property int dir: 1
                property int wave: 0
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool sel: index === win.current
                    readonly property bool header: modelData.kind === "Header"
                    readonly property bool isGroup: modelData.kind === "Group"
                    readonly property bool isApp: modelData.kind === "App"
                    readonly property bool isSum: modelData.kind === "Calc"
                    width: list.width
                    height: header ? 30 : isGroup ? 52 : isSum ? 60 : 46
                    radius: Theme.radiusControl
                    color: !sel && !header && rowMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                    // The entrance: each row 12 ms after the one above.
                    property real t: 0
                    opacity: t
                    transform: Translate {
                        x: (1 - row.t) * 28 * list.dir
                    }
                    function enter() {
                        if (Theme.reducedMotion || list.dir === 0 || row.index > 12) {
                            row.t = 1;
                            return;
                        }
                        row.t = 0;
                        arrive.restart();
                    }
                    SequentialAnimation {
                        id: arrive
                        PauseAnimation {
                            duration: row.index * 12
                        }
                        NumberAnimation {
                            target: row
                            property: "t"
                            to: 1
                            duration: 160
                            easing.type: Easing.OutCubic
                        }
                    }
                    Component.onCompleted: enter()
                    Connections {
                        target: list
                        function onWaveChanged() {
                            row.enter();
                        }
                    }
                    Accessible.role: header ? Accessible.Heading : Accessible.ListItem
                    Accessible.name: header ? modelData.title : isSum ? "Answer " + modelData.title : modelData.title + ", " + modelData.kind

                    // A section's name over its rows while searching.
                    Label {
                        visible: row.header
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 6
                        text: row.modelData.title.toUpperCase()
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        font.letterSpacing: 1.2
                        color: Theme.muted
                    }
                    Label {
                        visible: row.header
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 6
                        text: row.header ? String(row.modelData.count) : ""
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        color: Theme.muted
                    }

                    // An app's own icon; the shell's line icon for the rest.
                    Item {
                        id: mark
                        visible: !row.header
                        x: 10
                        anchors.verticalCenter: parent.verticalCenter
                        width: row.isGroup || row.isSum ? 36 : 30
                        height: width
                        IconImage {
                            anchors.centerIn: parent
                            visible: row.isApp
                            implicitSize: 28
                            source: row.isApp ? Quickshell.iconPath(row.modelData.icon, "application-x-executable") : ""
                        }
                        // The line icon alone, no square behind it, drawn bolder and in
                        // the text's colour so it reads at a glance (ADR 0217).
                        Icon {
                            anchors.centerIn: parent
                            visible: !row.isApp
                            name: row.modelData.icon || ""
                            size: row.isGroup || row.isSum ? 24 : 22
                            weight: 2
                            color: row.sel ? Theme.accent : Theme.text
                        }
                    }
                    Column {
                        visible: !row.header
                        anchors.left: mark.right
                        anchors.leftMargin: 14
                        anchors.right: right.left
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        Label {
                            width: parent.width
                            // The letters that matched, lit.
                            textFormat: win.searching && !row.isSum ? Text.StyledText : Text.PlainText
                            text: win.searching && !row.isSum ? MenuText.marked(win.query, row.modelData.title, Theme.accent) : row.isSum ? "= " + row.modelData.title : row.modelData.title
                            font.family: row.isSum ? Theme.fontMono : Theme.font
                            font.pixelSize: row.isSum ? 24 : row.isGroup ? 17 : 16
                            font.weight: row.isGroup || row.isSum ? Font.DemiBold : Font.Normal
                            elide: Text.ElideRight
                            color: row.sel ? Theme.text : row.isSum ? Theme.text : Theme.text
                        }
                    }
                    // Right: a chevron for a group, the live word for an entry; the
                    // selected row's own key (ADR 0196) teaches the key that
                    // skips the menu next time.
                    Row {
                        id: right
                        visible: !row.header
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8
                        Label {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: !chord.visible && text !== ""
                            text: row.isSum || row.isGroup ? "" : win.hint(row.modelData.id)
                            font.family: Theme.fontMono
                            font.pixelSize: 12
                            elide: Text.ElideLeft
                            width: Math.min(implicitWidth, 150)
                            color: row.sel ? Theme.subtext : Theme.muted
                        }
                        KeyChord {
                            id: chord
                            readonly property var action: row.isApp || row.isGroup || row.isSum || row.header ? null : Actions.byId(row.modelData.id)
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.sel && action !== null && action.key !== undefined
                            keys: visible ? action.key : []
                            quiet: true
                        }
                        Icon {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: row.isGroup
                            name: "chevron-right"
                            size: 16
                            color: row.sel ? Theme.accent : Theme.muted
                        }
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        enabled: !row.header
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: win.enter(row.modelData)
                    }
                }
            }

            // Nothing found: say so, and what does work.
            Column {
                Layout.fillWidth: true
                visible: Ui.menuPage === "" && win.results.length === 0
                topPadding: 18
                bottomPadding: 18
                spacing: 6
                Label {
                    width: parent.width
                    text: "Nothing matches “" + field.text + "”."
                    font.pixelSize: 15
                    horizontalAlignment: Text.AlignHCenter
                }
                Label {
                    width: parent.width
                    text: "Try fewer letters, a word like wifi, sound or lock, or a sum like 12*7."
                    small: true
                    color: Theme.muted
                    horizontalAlignment: Text.AlignHCenter
                }
            }
        }
    }
}
