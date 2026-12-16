import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import qs.services
import qs.components

// The Simurvan menu (ADR 0188, narrow and grouped since ADR 0195): SUPER+Space,
// or the bar's saffron square. At rest it is seven groups (Apps, Projects,
// Style, Setup, Switches, Tools, Session), each with a live word on the
// right; Enter or Right opens one, Left or Backspace goes back. Typing
// searches everything at once. Up/Down (or Ctrl+J/K) to move, Esc to close. It is a
// layer of the shell, so it opens with no new process; fuzzel stays the
// fallback when the shell is not running (keys.lua).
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
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "simurvan-menu"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    property var results: []
    property int current: 0
    // The open group ("" at the top).
    property string group: ""
    readonly property string groupTitle: {
        const g = Menu.groups.find(x => x[0] === win.group);
        return g ? g[1] : "";
    }
    function refresh() {
        win.results = field.text !== "" ? Menu.search(field.text) : (win.group === "" ? Menu.groupItems() : Menu.inGroup(win.group));
        win.current = 0;
        list.positionViewAtBeginning();
    }
    function enter(it) {
        if (!it) return;
        if (it.kind === "Group") { list.dir = 1; win.group = it.id.slice(6); field.text = ""; win.refresh(); list.wave++; }
        else Menu.open(it);
    }
    function up() {
        if (win.group === "") return false;
        const was = "group:" + win.group;
        list.dir = -1;
        win.group = "";
        win.refresh();
        list.wave++;
        win.current = Math.max(0, win.results.findIndex(x => x.id === was));
        return true;
    }
    // The live word beside a group.
    function hint(id) {
        switch (id) {
        case "group:apps": return String(Menu.inGroup("apps").length);
        case "group:projects": return Projects.currentName;
        case "group:style": return Theme.data.name ? Theme.data.name.charAt(0).toUpperCase() + Theme.data.name.slice(1) : "";
        case "group:setup": return Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : "";
        case "group:switches": return Status.dnd ? "Quiet" : "";
        case "panel:wifi": return Status.wifi && Status.wifi.ssid ? Status.wifi.ssid : "Off";
        case "panel:battery": return Status.battery ? Status.battery.percent + "%" : "";
        case "panel:display": return Status.brightness !== null ? Status.brightness + "%" : "";
        case "toggle:dnd": return Status.dnd ? "On" : "Off";
        case "toggle:night": return Status.nightLight ? "On" : "Off";
        case "menu:appearance": return win.hint("group:style");
        default: return "";
        }
    }
    // The IPC's `menu <group>` while the menu is open: the same move as Enter.
    Connections {
        target: Ui
        function onMenuGroupChanged() {
            if (!win.open || Ui.menuGroup === win.group) return;
            list.dir = Ui.menuGroup === "" ? -1 : 1;
            win.group = Ui.menuGroup;
            field.text = "";
            win.refresh();
            list.wave++;
        }
    }
    onOpenChanged: if (open) { list.dir = 1; win.group = Ui.menuGroup; field.text = ""; refresh(); Qt.callLater(() => field.input.forceActiveFocus()); }

    // The desktop dims a little behind it; a click there closes it.
    // The scene (ADR 0195): the desktop dims, darker toward the edges, as
    // a room does when the lights go down; the card rises into the light.
    // 180 ms in all, nothing with reduced motion. It starts part of the way
    // in, so the very first frame after the key already shows the menu.
    property real shown: 0
    NumberAnimation { id: reveal; target: win; property: "shown"; from: 0.45; to: 1; duration: 180; easing.type: Easing.OutCubic }
    onVisibleChanged: {
        if (!visible) { reveal.stop(); shown = 0; }
        else if (Theme.reducedMotion) shown = 1;
        else reveal.restart();
    }
    Rectangle {
        anchors.fill: parent
        opacity: win.shown
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, 0.5)
        MouseArea { anchors.fill: parent; onClicked: Ui.launcherOpen = false }
    }
    Rectangle {
        anchors.fill: parent
        opacity: win.shown * 0.9
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(0, 0, 0, Theme.dark ? 0.55 : 0.18) }
            GradientStop { position: 0.3; color: "transparent" }
            GradientStop { position: 0.7; color: "transparent" }
            GradientStop { position: 1.0; color: Qt.rgba(0, 0, 0, Theme.dark ? 0.55 : 0.18) }
        }
    }

    Card {
        id: card
        frame: true
        width: Ui.menuPage === "appearance" ? Math.min(640, win.width - 48) : Math.min(380, win.width - 48)
        height: col.implicitHeight + 24
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(win.height * 0.18 + (1 - win.shown) * 18)
        opacity: win.shown
        Behavior on height { NumberAnimation { duration: Theme.reducedMotion ? 0 : 180; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: Theme.reducedMotion ? 0 : 180; easing.type: Easing.OutCubic } }
        MouseArea { anchors.fill: parent }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 10

            // Appearance, in the menu's own card (ADR 0195).
            // Built only while it is open: the menu itself stays seven rows.
            Loader {
                id: appearance
                Layout.fillWidth: true
                active: Ui.menuPage === "appearance"
                visible: active
                sourceComponent: AppearanceView {
                    focus: true
                    onBack: { Ui.menuPage = ""; field.input.forceActiveFocus(); }
                    Keys.onEscapePressed: back()
                    Component.onCompleted: forceActiveFocus()
                }
            }

            // The field: a saffron mark, the words, the count.
            Rectangle {
                visible: Ui.menuPage === ""
                Layout.fillWidth: true
                implicitHeight: 40
                color: "transparent"
                // Where you are: Simurvan, or Simurvan › Setup.
                Label {
                    id: crumb
                    anchors.left: parent.left
                    anchors.leftMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    text: win.group === "" ? "Simurvan" : "Simurvan ›  " + win.groupTitle
                    font.family: Theme.fontMono
                    font.pixelSize: 12
                    color: Theme.accent
                }
                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.border }
                Field {
                    id: field
                    anchors.left: crumb.right
                    anchors.leftMargin: 10
                    anchors.right: count.left
                    anchors.verticalCenter: parent.verticalCenter
                    placeholder: "Go…"
                    plain: true
                    forwardKeys: [keys]
                    onTextChanged: { list.dir = 0; win.refresh(); }
                    onAccepted: win.enter(win.results[win.current])
                }
                Label {
                    id: count
                    anchors.right: parent.right
                    anchors.rightMargin: 14
                    anchors.verticalCenter: parent.verticalCenter
                    text: field.text === "" ? "" : win.results.length
                    font.family: Theme.fontMono
                    small: true
                    color: Theme.muted
                }
            }

            Item {
                id: keys
                Keys.onPressed: event => {
                    const n = win.results.length;
                    const ctrl = event.modifiers & Qt.ControlModifier;
                    const empty = field.text === "";
                    if (event.key === Qt.Key_Escape) { if (!empty) field.text = ""; else if (!win.up()) Ui.launcherOpen = false; }
                    else if (empty && (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace)) { if (!win.up()) return; }
                    else if (empty && event.key === Qt.Key_Right) { const it = win.results[win.current]; if (it && it.kind === "Group") win.enter(it); else return; }
                    else if (event.key === Qt.Key_Down || (ctrl && event.key === Qt.Key_J) || event.key === Qt.Key_Tab) win.current = Math.min(n - 1, win.current + 1);
                    else if (event.key === Qt.Key_Up || (ctrl && event.key === Qt.Key_K) || event.key === Qt.Key_Backtab) win.current = Math.max(0, win.current - 1);
                    else if (event.key === Qt.Key_PageDown) win.current = Math.min(n - 1, win.current + 8);
                    else if (event.key === Qt.Key_PageUp) win.current = Math.max(0, win.current - 8);
                    else return;
                    list.positionViewAtIndex(win.current, ListView.Contain);
                    event.accepted = true;
                }
            }

            ListView {
                id: list
                visible: Ui.menuPage === ""
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(win.results.length, 10) * 38
                clip: true
                model: win.results
                currentIndex: win.current
                boundsBehavior: Flickable.StopAtBounds
                // One light glides from row to row instead of rows switching on.
                highlightMoveDuration: Theme.reducedMotion ? 0 : 120
                highlightMoveVelocity: -1
                highlightResizeDuration: 0
                highlightResizeVelocity: -1
                highlightFollowsCurrentItem: true
                highlight: Rectangle { color: Theme.raised }
                // A group opens like a camera moving in: the rows come from the
                // side they lead to, one after another.
                property int dir: 1
                property int wave: 0
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool sel: index === win.current
                    width: list.width
                    height: 38
                    radius: Theme.radiusControl
                    color: !sel && rowMouse.containsMouse ? Qt.rgba(Theme.raised.r, Theme.raised.g, Theme.raised.b, 0.5) : "transparent"
                    // The entrance: each row 12 ms after the one above.
                    property real t: 0
                    opacity: t
                    transform: Translate { x: (1 - row.t) * 28 * list.dir }
                    function enter() {
                        if (Theme.reducedMotion || list.dir === 0 || row.index > 12) { row.t = 1; return; }
                        row.t = 0;
                        arrive.restart();
                    }
                    SequentialAnimation {
                        id: arrive
                        PauseAnimation { duration: row.index * 12 }
                        NumberAnimation { target: row; property: "t"; to: 1; duration: 160; easing.type: Easing.OutCubic }
                    }
                    Component.onCompleted: enter()
                    Connections { target: list; function onWaveChanged() { row.enter(); } }
                    Accessible.role: Accessible.ListItem
                    Accessible.name: modelData.title + ", " + modelData.kind
                    // An app's own icon; the shell's line icon for the rest.
                    Item {
                        id: mark
                        x: 12
                        anchors.verticalCenter: parent.verticalCenter
                        width: 20; height: 20
                        IconImage {
                            anchors.fill: parent
                            visible: row.modelData.kind === "App"
                            source: row.modelData.kind === "App" ? Quickshell.iconPath(row.modelData.icon, "application-x-executable") : ""
                        }
                        Icon {
                            anchors.centerIn: parent
                            visible: row.modelData.kind !== "App"
                            name: row.modelData.icon
                            size: 16
                            color: row.sel ? Theme.accent : Theme.muted
                        }
                    }
                    Label {
                        anchors.left: mark.right
                        anchors.leftMargin: 12
                        anchors.right: kind.left
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.title
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        color: row.sel ? Theme.accent : Theme.text
                    }
                    Label {
                        id: kind
                        anchors.right: chev.visible ? chev.left : parent.right
                        anchors.rightMargin: chev.visible ? 8 : 14
                        anchors.verticalCenter: parent.verticalCenter
                        // A group: its live word and a chevron; a search hit: its kind.
                        text: field.text !== "" ? row.modelData.kind : win.hint(row.modelData.id)
                        visible: !chord.visible
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        elide: Text.ElideLeft
                        width: Math.min(implicitWidth, 130)
                        color: Theme.muted
                    }
                    // The selected row shows its own key (ADR 0196): the
                    // menu teaches the key that skips it next time.
                    KeyChord {
                        id: chord
                        readonly property var action: row.modelData.kind === "App" || row.modelData.kind === "Group" ? null : Actions.byId(row.modelData.id)
                        anchors.right: parent.right
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        visible: row.sel && action !== null && action.key !== undefined
                        keys: visible ? action.key : []
                        quiet: true
                    }
                    Icon {
                        id: chev
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        visible: row.modelData.kind === "Group"
                        name: "chevron-right"
                        size: 14
                        color: row.sel ? Theme.accent : Theme.muted
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: win.enter(row.modelData)
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                visible: Ui.menuPage === "" && win.results.length === 0
                text: "Nothing matches “" + field.text + "”."
                color: Theme.muted
                horizontalAlignment: Text.AlignHCenter
                topPadding: 8
                bottomPadding: 8
            }

            KeyHints {
                visible: Ui.menuPage === ""
                Layout.fillWidth: true
                hints: win.group === "" && field.text === "" ? [["↑↓", "Move"], ["Enter", "Open"], ["Esc", "Close"]] : [["↑↓", "Move"], ["←", "Back"], ["Esc", "Close"]]
            }
        }
    }
}
