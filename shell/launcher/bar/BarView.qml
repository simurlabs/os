import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Bar, a page of the menu's System tab (ADR 0340): where the bar sits,
// shown on a small screen. Each edge of the picture is the bar's place;
// a click on one, or the arrow toward it, moves the bar there at once.
// Under it, the clock's format (ADR 0353): the date beside the time, and
// 24 hours or 12 with AM or PM, each a switch that Enter, Space or a click
// flips (Tab reaches them, Up and Down move between them); then its icons
// put back in their first order, and Bar mode (every part by its letter).
// Between the picture and the clock, the bar's look (ADR 0377): five small
// pictures, Strip, Float, Island, Capsule and Bare; Tab reaches them, Left
// and Right (or 1 to 5) choose at once, a click too.
FocusScope {
    id: root
    signal back
    implicitHeight: col.implicitHeight

    readonly property var edges: ["top", "right", "bottom", "left"]
    property string hovered: ""
    function place(edge) {
        Ui.setBarEdge(edge);
    }
    Keys.onPressed: event => {
        Ui.key(event, true);
        Ui.keysShown = true;
        // On the clock's switches Up and Down move between them; above
        // the first, the keys go back to the picture.
        // From the picture, Tab goes to the looks first (ADR 0377).
        // Ctrl+Tab and Ctrl+1 to 4 stay the menu's own (review on #462).
        const plain = !(event.modifiers & Qt.ControlModifier);
        if (plain && event.key === Qt.Key_Tab && !looks.activeFocus && !dateRow.activeFocus && !hoursRow.activeFocus) {
            looks.forceActiveFocus();
            event.accepted = true;
            return;
        }
        if (looks.activeFocus) {
            // The looks sit above the picture: Down goes to it, Tab on to
            // the clock's switches, Up stays.
            if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
                looks.focus = false;
                root.forceActiveFocus();
                event.accepted = true;
                return;
            }
            if (plain && event.key === Qt.Key_Tab) {
                dateRow.forceActiveFocus();
                event.accepted = true;
                return;
            }
            if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
                event.accepted = true;
                return;
            }
        }
        if (dateRow.activeFocus || hoursRow.activeFocus) {
            if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
                hoursRow.forceActiveFocus();
                event.accepted = true;
                return;
            }
            if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
                // A FocusScope gives focus back to its focused child, so
                // the row lets go of it first (as InstallView.takeKeys).
                if (hoursRow.activeFocus) {
                    dateRow.forceActiveFocus();
                } else {
                    dateRow.focus = false;
                    root.forceActiveFocus();
                }
                event.accepted = true;
                return;
            }
        }
        // The edges are the screen's own, drawn where they are in any
        // language: the arrows are too (review on #400).
        if (event.key === Qt.Key_Up)
            root.place("top");
        else if (event.key === Qt.Key_Down)
            root.place("bottom");
        else if (event.key === Qt.Key_Left)
            root.place("left");
        else if (event.key === Qt.Key_Right)
            root.place("right");
        else if (event.key === Qt.Key_Escape)
            Ui.launcherOpen = false;
        else if (event.key === Qt.Key_Backspace)
            root.back();
        else if (event.key === Qt.Key_R)
            Ui.resetBarOrder();
        else
            return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 16

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            IconButton {
                name: "chevron-left"
                size: 18
                label: "Back to System"
                onClicked: root.back()
            }
            Label {
                Layout.fillWidth: true
                text: "Bar"
                font.pixelSize: 16
                strong: true
            }
        }

        // ---- The bar's look (ADR 0377), first on the page (Saman,
        // 2026-12-30: the bars shown at the top).
        FocusScope {
            id: looks
            Layout.alignment: Qt.AlignHCenter
            implicitWidth: lookRow.implicitWidth
            implicitHeight: lookRow.implicitHeight
            activeFocusOnTab: true
            readonly property var names: ["strip", "float", "island", "capsule", "bare"]
            readonly property int at: Math.max(0, names.indexOf(Ui.barStyle))
            property string pointed: ""
            Accessible.role: Accessible.List
            Accessible.name: "Bar style"
            function step(by) {
                Ui.setBarStyle(names[(at + by + names.length) % names.length]);
            }
            Keys.onPressed: event => {
                Ui.key(event, true);
                Ui.keysShown = true;
                if (event.key === Qt.Key_Left || event.key === Qt.Key_H)
                    looks.step(-1);
                else if (event.key === Qt.Key_Right || event.key === Qt.Key_L)
                    looks.step(1);
                else if (event.key === Qt.Key_Home)
                    Ui.setBarStyle(names[0]);
                else if (event.key === Qt.Key_End)
                    Ui.setBarStyle(names[names.length - 1]);
                else if (!(event.modifiers & Qt.ControlModifier) && event.key >= Qt.Key_1 && event.key <= Qt.Key_5)
                    Ui.setBarStyle(names[event.key - Qt.Key_1]);
                else
                    return;
                event.accepted = true;
            }
            Row {
                id: lookRow
                spacing: 6
                Repeater {
                    model: looks.names
                    Item {
                        id: tile
                        required property string modelData
                        readonly property bool on: Ui.barStyle === modelData
                        // One light (ADR 0367): the keys' choice, or the
                        // pointer's, drawn as one soft fill.
                        readonly property bool tileLit: Ui.keysShown ? (looks.activeFocus && on) : looks.pointed === modelData
                        width: 88
                        height: 76
                        Accessible.role: Accessible.ListItem
                        Accessible.name: tileName.text + (on ? ", chosen" : "")
                        Accessible.selected: on
                        Rectangle {
                            anchors.fill: parent
                            radius: Theme.radiusInner
                            color: tile.tileLit ? Theme.cursorFill : "transparent"
                        }
                        // A small screen with the bar on its foot, drawn as
                        // the style draws it.
                        Rectangle {
                            id: mini
                            x: 8
                            y: 6
                            width: 72
                            height: 42
                            radius: Theme.radiusSmall
                            color: Qt.alpha(Theme.base, 0.7)
                            border.width: 1
                            border.color: tile.on ? Theme.accent : Theme.border
                            clip: true
                            readonly property real band: 7
                            readonly property real off: tile.modelData === "strip" || tile.modelData === "bare" ? 0 : 3
                            // Strip and Float: one surface along the foot.
                            Rectangle {
                                visible: tile.modelData === "strip" || tile.modelData === "float"
                                x: mini.off
                                y: mini.height - mini.band - mini.off
                                width: mini.width - 2 * mini.off
                                height: mini.band
                                radius: tile.modelData === "float" ? 3 : 0
                                color: tile.on ? Theme.accent : Qt.alpha(Theme.text, 0.45)
                            }
                            // Island: three pieces; Capsule: one, round.
                            Repeater {
                                model: tile.modelData === "island" ? [[3, 20], [27, 18], [50, 19]] : tile.modelData === "capsule" ? [[18, 36]] : []
                                Rectangle {
                                    required property var modelData
                                    x: modelData[0]
                                    y: mini.height - mini.band - mini.off
                                    width: modelData[1]
                                    height: mini.band
                                    radius: tile.modelData === "capsule" ? mini.band / 2 : 3
                                    color: tile.on ? Theme.accent : Qt.alpha(Theme.text, 0.45)
                                }
                            }
                            // Bare: the bar's marks alone on the picture.
                            Repeater {
                                model: tile.modelData === "bare" ? [[4, 12], [30, 12], [56, 12]] : []
                                Rectangle {
                                    required property var modelData
                                    x: modelData[0]
                                    y: mini.height - 5
                                    width: modelData[1]
                                    height: 2
                                    color: tile.on ? Theme.accent : Qt.alpha(Theme.text, 0.6)
                                }
                            }
                        }
                        Label {
                            id: tileName
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottom: parent.bottom
                            anchors.bottomMargin: 6
                            text: tile.modelData.charAt(0).toUpperCase() + tile.modelData.slice(1)
                            small: true
                            strong: tile.on
                            color: tile.on ? Theme.accent : tile.tileLit ? Theme.text : Theme.subtext
                        }
                        HoverHandler {
                            id: tileHover
                            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                            cursorShape: Qt.PointingHandCursor
                            onPointChanged: if (hovered) Ui.pointerMoved(tileHover.point.scenePosition)
                            onHoveredChanged: {
                                if (hovered)
                                    looks.pointed = tile.modelData;
                                else if (looks.pointed === tile.modelData)
                                    looks.pointed = "";
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: Ui.setBarStyle(tile.modelData)
                        }
                    }
                }
            }
        }

        // ---- The small screen: the bar on its edge, the other edges
        // waiting, each a place to click.
        Rectangle {
            id: screen
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 460
            Layout.preferredHeight: 190
            radius: Theme.radiusInner
            color: Qt.alpha(Theme.base, 0.7)
            border.width: 1
            border.color: Theme.border
            clip: true
            // Two windows, so the picture reads as a desktop.
            Rectangle {
                x: 100
                y: 50
                width: 170
                height: 90
                radius: Theme.radiusSmall
                color: Theme.surface
                border.width: 1
                border.color: Qt.alpha(Theme.accent, 0.5)
            }
            Rectangle {
                x: 282
                y: 50
                width: 98
                height: 90
                radius: Theme.radiusSmall
                color: Theme.surface
                border.width: 1
                border.color: Theme.border
            }
            Repeater {
                model: root.edges
                Item {
                    id: edge
                    required property string modelData
                    readonly property bool on: Ui.barEdge === edge.modelData
                    readonly property bool lit: root.hovered === edge.modelData
                    readonly property bool across: edge.modelData === "top" || edge.modelData === "bottom"
                    readonly property int thick: 18
                    x: edge.modelData === "right" ? screen.width - edge.width : 0
                    y: edge.modelData === "bottom" ? screen.height - edge.height : 0
                    width: edge.across ? screen.width : 44
                    height: edge.across ? 44 : screen.height
                    // The bar, or where it could go.
                    Rectangle {
                        // A place waits clear of the corners; the bar
                        // itself runs the whole edge.
                        readonly property real inset: edge.on ? 6 : 34
                        x: edge.across ? inset : edge.modelData === "right" ? parent.width - width - 6 : 6
                        y: edge.across ? (edge.modelData === "bottom" ? parent.height - height - 6 : 6) : inset
                        width: edge.across ? parent.width - 2 * inset : edge.thick
                        height: edge.across ? edge.thick : parent.height - 2 * inset
                        radius: height < width ? height / 2 : width / 2
                        color: edge.on ? Theme.accent : edge.lit ? Qt.alpha(Theme.accent, 0.28) : Qt.alpha(Theme.text, 0.06)
                        border.width: edge.on || edge.lit ? 0 : 1
                        border.color: Qt.alpha(Theme.text, 0.10)
                        Behavior on color {
                            ColorAnimation {
                                duration: Theme.motionFast
                            }
                        }
                        // The bar's own dots: the workspaces, the clock, the icons.
                        Repeater {
                            model: edge.on ? 3 : 0
                            Rectangle {
                                required property int index
                                readonly property real along: index === 0 ? 0.08 : index === 1 ? 0.5 : 0.92
                                width: edge.across ? (index === 1 ? 26 : 14) : 6
                                height: edge.across ? 6 : (index === 1 ? 26 : 14)
                                radius: Math.min(width, height) / 2
                                color: Qt.alpha(Theme.accentInk, 0.75)
                                x: edge.across ? parent.width * along - width / 2 : (parent.width - width) / 2
                                y: edge.across ? (parent.height - height) / 2 : parent.height * along - height / 2
                            }
                        }
                    }
                    Label {
                        anchors.centerIn: parent
                        anchors.horizontalCenterOffset: edge.across ? 0 : edge.modelData === "right" ? -40 : 40
                        anchors.verticalCenterOffset: !edge.across ? 0 : edge.modelData === "bottom" ? -30 : 30
                        visible: edge.lit && !edge.on
                        text: edge.modelData.charAt(0).toUpperCase() + edge.modelData.slice(1)
                        small: true
                        strong: true
                        color: Theme.accent
                    }
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onEntered: root.hovered = edge.modelData
                        onExited: if (root.hovered === edge.modelData)
                            root.hovered = ""
                        onClicked: root.place(edge.modelData)
                    }
                }
            }
        }
        Label {
            Layout.alignment: Qt.AlignHCenter
            text: "The bar is at the " + Ui.barEdge
            small: true
            color: Theme.subtext
        }

        // ---- The clock (ADR 0353): also a middle click on the clock.
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 4
            ToggleRow {
                id: dateRow
                icon: "calendar"
                title: "Show the date"
                on: Clock.choice.date
                onFlip: Clock.setChoice({
                    date: !Clock.choice.date,
                    hours: Clock.choice.hours
                })
            }
            ToggleRow {
                id: hoursRow
                icon: "clock"
                title: "24-hour clock"
                detail: Clock.choice.hours === 24 ? "" : "12 hours, AM and PM"
                on: Clock.choice.hours === 24
                onFlip: Clock.setChoice({
                    date: Clock.choice.date,
                    hours: Clock.choice.hours === 24 ? 12 : 24
                })
            }
        }

        // ---- Two quiet rows.
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: rows.implicitHeight
            radius: Theme.radiusInner
            color: Qt.alpha(Theme.raised, 0.45)
            ColumnLayout {
                id: rows
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: 0
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 52
                    Layout.leftMargin: 16
                    Layout.rightMargin: 12
                    Label {
                        Layout.fillWidth: true
                        text: "Icon order"
                    }
                    Button {
                        text: "Put back in order"
                        onClicked: Ui.resetBarOrder()
                    }
                    KeyChord {
                        keys: ["R"]
                    }
                }
                Hairline {
                    Layout.fillWidth: true
                    Layout.leftMargin: 16
                    Layout.rightMargin: 16
                }
                RowLayout {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 52
                    Layout.leftMargin: 16
                    Layout.rightMargin: 16
                    Label {
                        Layout.fillWidth: true
                        text: "Bar mode, every part by its letter"
                    }
                    KeyChord {
                        keys: ["SUPER", "X"]
                    }
                }
            }
        }
    }

    // A plain row that is on or off: Enter, Space or a click flips it; no
    // side arrows (ADR 0344). It says Enabled, with a check, or Disabled.
    component ToggleRow: PanelRow {
        property bool on: false
        readonly property bool toggles: true
        signal flip
        Layout.fillWidth: true
        value: on ? "Enabled" : "Disabled"
        valueColor: on ? Theme.accent : Theme.muted
        tick: on
        onActivated: flip()
    }
}
