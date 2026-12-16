import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import qs.services
import qs.components

// The Simurvan menu (ADR 0188): SUPER+Space, or the bar's saffron square.
// One field, one list: apps, every panel, the session. Type to find,
// Up/Down (or Ctrl+J/K) to move, Enter to open, Esc to close. It is a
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
    function refresh() {
        win.results = Menu.search(field.text);
        win.current = 0;
        list.positionViewAtBeginning();
    }
    onOpenChanged: if (open) { field.text = ""; refresh(); Qt.callLater(() => field.input.forceActiveFocus()); }

    // The desktop dims a little behind it; a click there closes it.
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, 0.45)
        MouseArea { anchors.fill: parent; onClicked: Ui.launcherOpen = false }
    }

    Card {
        id: card
        width: Math.min(640, win.width - 48)
        height: col.implicitHeight + 24
        anchors.horizontalCenter: parent.horizontalCenter
        y: Math.round(win.height * 0.18)
        MouseArea { anchors.fill: parent }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 10

            // The field: a saffron mark, the words, the count.
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: 48
                radius: Theme.radiusControl
                color: Theme.base
                border.color: Theme.accent
                border.width: Theme.borderWidth
                Rectangle { width: 3; height: parent.height; color: Theme.accent }
                Icon { id: glass; anchors.left: parent.left; anchors.leftMargin: 16; anchors.verticalCenter: parent.verticalCenter; name: "search"; size: 18; color: Theme.accent }
                Field {
                    id: field
                    anchors.left: glass.right
                    anchors.leftMargin: 6
                    anchors.right: count.left
                    anchors.verticalCenter: parent.verticalCenter
                    placeholder: "Search apps, settings and actions"
                    plain: true
                    forwardKeys: [keys]
                    onTextChanged: win.refresh()
                    onAccepted: Menu.open(win.results[win.current])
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
                    if (event.key === Qt.Key_Escape) Ui.launcherOpen = false;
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
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(win.results.length, 9) * 44
                clip: true
                model: win.results
                currentIndex: win.current
                boundsBehavior: Flickable.StopAtBounds
                highlightMoveDuration: 0
                delegate: Rectangle {
                    id: row
                    required property var modelData
                    required property int index
                    readonly property bool sel: index === win.current
                    width: list.width
                    height: 44
                    radius: Theme.radiusControl
                    color: sel ? Theme.accentSoft : (rowMouse.containsMouse ? Theme.raised : "transparent")
                    Accessible.role: Accessible.ListItem
                    Accessible.name: modelData.title + ", " + modelData.kind
                    Rectangle { visible: row.sel; width: 2; height: parent.height; color: Theme.accent }
                    // An app's own icon; the shell's line icon for the rest.
                    Item {
                        id: mark
                        x: 14
                        anchors.verticalCenter: parent.verticalCenter
                        width: 24; height: 24
                        IconImage {
                            anchors.fill: parent
                            visible: row.modelData.kind === "App"
                            source: row.modelData.kind === "App" ? Quickshell.iconPath(row.modelData.icon, "application-x-executable") : ""
                        }
                        Icon {
                            anchors.centerIn: parent
                            visible: row.modelData.kind !== "App"
                            name: row.modelData.icon
                            size: 18
                            color: row.sel ? Theme.accent : Theme.subtext
                        }
                    }
                    Label {
                        anchors.left: mark.right
                        anchors.leftMargin: 12
                        anchors.right: kind.left
                        anchors.rightMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.title
                        font.pixelSize: 14
                        strong: row.sel
                        color: row.sel ? Theme.text : Theme.subtext
                    }
                    Label {
                        id: kind
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.modelData.kind
                        font.family: Theme.fontMono
                        font.pixelSize: 11
                        color: row.sel ? Theme.accent : Theme.muted
                    }
                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Menu.open(row.modelData)
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                visible: win.results.length === 0
                text: "Nothing matches “" + field.text + "”."
                color: Theme.muted
                horizontalAlignment: Text.AlignHCenter
                topPadding: 8
                bottomPadding: 8
            }

            KeyHints {
                Layout.fillWidth: true
                hints: [["↑↓", "Move"], ["Enter", "Open"], ["Esc", "Close"]]
            }
        }
    }
}
