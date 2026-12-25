import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components
import "../services/DriveAsk.js" as DriveAsk

// A locked drive asks for its passphrase (ADR 0318, after 0316): one card,
// on the screen in use, beside the bar at the middle of its edge, clear of the
// notifications' corner and the panels. It shows the oldest drive
// waiting: its name and size, what it is, or that the last passphrase did
// not open it. The card takes the keyboard only once it is clicked, so a
// drive plugged in while typing elsewhere never takes the words typed.
// Enter unlocks, Esc leaves it locked, Ctrl+H shows the passphrase. The
// passphrase goes to the watcher and is cleared from the field at once.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property var ask: onThisScreen && Drives.asks.length > 0 ? Drives.asks[0] : null
    // Beside the bar on every edge (Greptile on #377).
    readonly property var at: DriveAsk.place(Ui.barEdge, Ui.barThickness, 12)

    WlrLayershell.namespace: "simurvan-drive-ask"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    exclusionMode: ExclusionMode.Ignore
    anchors.top: at.top
    anchors.bottom: at.bottom
    anchors.left: at.left
    anchors.right: at.right
    margins.top: at.mTop
    margins.bottom: at.mBottom
    margins.left: at.mLeft
    margins.right: at.mRight
    implicitWidth: 420
    implicitHeight: card.implicitHeight
    color: "transparent"
    visible: ask !== null

    // A new question (another drive, or the same asked again): an empty
    // field, the passphrase hidden.
    onAskChanged: {
        pass.text = "";
        pass.reveal = false;
    }

    // The question a button's press began on (review on #377): a click
    // answers only that one, so a question that changed under a held
    // pointer is never answered by its release.
    property int held: -1

    // `held`: the question a pointer's press began on, or -1 for a key
    // (Enter, Esc) or an assistive action, which answer the question shown
    // (Greptile on #377: a press that ended without a click never lingers
    // into a key's answer).
    function unlock(held) {
        const id = DriveAsk.target(held, win.ask);
        if (id < 0 || pass.text === "")
            return;
        const p = pass.text;
        pass.text = "";
        Drives.unlock(id, p);
    }
    function leave(held) {
        const id = DriveAsk.target(held, win.ask);
        if (id < 0)
            return;
        pass.text = "";
        Drives.leave(id);
    }

    Card {
        id: card
        width: parent.width
        implicitHeight: col.implicitHeight + 32
        frame: true

        // A click anywhere on the card gives it the keyboard.
        MouseArea {
            anchors.fill: parent
            onPressed: mouse => {
                pass.input.forceActiveFocus();
                mouse.accepted = false;
            }
        }

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 16
            spacing: 12

            Keys.onEscapePressed: win.leave(-1)

            RowLayout {
                spacing: 12
                Icon {
                    name: "lock"
                    size: 26
                    color: Theme.text
                }
                Label {
                    text: "A drive is locked"
                    font.pixelSize: 22
                    font.weight: Font.Medium
                    color: Theme.text
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: inner.implicitHeight + 28
                color: "transparent"
                radius: Theme.radiusSmall
                border.color: Theme.accent
                border.width: 2

                ColumnLayout {
                    id: inner
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 14
                    spacing: 8

                    Label {
                        Layout.fillWidth: true
                        text: DriveAsk.line(win.ask, Drives.asks)
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        font.features: {
                            "tnum": 1
                        }
                        color: Theme.text
                        elide: Text.ElideRight
                    }
                    Label {
                        Layout.fillWidth: true
                        text: DriveAsk.note(win.ask)
                        font.pixelSize: 12
                        color: win.ask && win.ask.again ? Theme.accent : Theme.subtext
                        wrapMode: Text.WordWrap
                        Accessible.role: win.ask && win.ask.again ? Accessible.AlertMessage : Accessible.StaticText
                    }
                    Field {
                        id: pass
                        Layout.fillWidth: true
                        secret: true
                        placeholder: "Passphrase"
                        onAccepted: win.unlock(-1)
                        Keys.onEscapePressed: win.leave(-1)
                    }
                    RowLayout {
                        spacing: 8
                        Button {
                            text: "Unlock"
                            primary: true
                            onPressed: win.held = win.ask ? win.ask.id : -1
                            onClicked: pointer => win.unlock(pointer ? win.held : -1)
                        }
                        Button {
                            text: "Leave locked"
                            onPressed: win.held = win.ask ? win.ask.id : -1
                            onClicked: pointer => win.leave(pointer ? win.held : -1)
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: text !== ""
                        text: DriveAsk.more(Drives.asks.length)
                        font.pixelSize: 12
                        color: Theme.subtext
                    }
                }
            }
        }
    }
}
