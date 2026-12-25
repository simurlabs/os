import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Widgets
import qs.services
import qs.components
import "../services/PolkitAsk.js" as PolkitAsk

// An administrator's password, asked for (ADR 0323): when a program asks
// polkit for a right it needs (an update, a service, a disk), the screen in
// use dims and one card asks, in the shell's own words and look. The card
// says what will be done (polkit's message, as the thing done), the exact
// action asked for, and who answers; the password field is the lock
// screen's (ADR 0250): what is typed draws one accent line from the middle,
// and the keyboard layout sits in the field, since a password typed in the
// wrong layout is the commonest wrong password. Enter allows, Esc cancels;
// a wrong password says so under the field and the field empties.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    // The request (Quickshell's AuthFlow, or a stand-in with its names).
    property var flow: null
    readonly property bool onThisScreen: !Hyprland.focusedMonitor || Hyprland.focusedMonitor.name === modelData.name
    readonly property bool asking: flow !== null && !flow.isCompleted && onThisScreen

    WlrLayershell.namespace: "simurvan-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: asking ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore
    anchors.top: true
    anchors.bottom: true
    anchors.left: true
    anchors.right: true
    color: "transparent"
    visible: asking

    function allow() {
        if (!win.flow || pass.text === "")
            return;
        const p = pass.text;
        pass.text = "";
        win.flow.submit(p);
    }
    function cancel() {
        pass.text = "";
        if (win.flow)
            win.flow.cancelAuthenticationRequest();
    }

    // The desktop, dimmed: the card is the one thing to answer.
    Rectangle {
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, Theme.dark ? 0.5 : 0.3)
    }

    Card {
        id: card
        anchors.centerIn: parent
        width: 440
        implicitHeight: col.implicitHeight + 40
        frame: true

        ColumnLayout {
            id: col
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 20
            spacing: 16
            Keys.onEscapePressed: win.cancel()

            RowLayout {
                spacing: 12
                Icon {
                    name: "shield"
                    size: 26
                    color: Theme.text
                }
                Label {
                    text: "Allow a change"
                    font.pixelSize: 22
                    font.weight: Font.Medium
                    color: Theme.text
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 4
                Label {
                    Layout.fillWidth: true
                    text: PolkitAsk.what(win.flow ? win.flow.message : "")
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                    color: Theme.text
                    wrapMode: Text.WordWrap
                }
                Label {
                    Layout.fillWidth: true
                    text: win.flow ? win.flow.actionId : ""
                    font.family: Theme.fontMono
                    font.pixelSize: 11
                    color: Theme.muted
                    elide: Text.ElideMiddle
                }
            }

            // Who answers: their picture (or the person glyph) and name.
            RowLayout {
                spacing: 10
                ClippingRectangle {
                    id: face
                    readonly property var tries: PolkitAsk.pictures(win.flow ? win.flow.selectedIdentity : null, Quickshell.env("USER"), Quickshell.env("HOME"))
                    property int at: 0
                    onTriesChanged: at = 0
                    implicitWidth: 32
                    implicitHeight: 32
                    radius: 16
                    color: Theme.accentSoft
                    Image {
                        id: picture
                        anchors.fill: parent
                        source: face.at < face.tries.length ? "file://" + face.tries[face.at] : ""
                        sourceSize: Qt.size(64, 64)
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: false
                        visible: status === Image.Ready
                        // Not there: the next place, then the glyph.
                        onStatusChanged: if (status === Image.Error)
                            face.at += 1
                    }
                    Icon {
                        anchors.centerIn: parent
                        visible: picture.status !== Image.Ready
                        name: "user"
                        size: 18
                        color: Theme.accent
                    }
                }
                Label {
                    text: PolkitAsk.who(win.flow ? win.flow.selectedIdentity : null)
                    font.pixelSize: 14
                    color: Theme.text
                }
            }

            Item {
                Layout.fillWidth: true
                implicitHeight: pass.height + 2
                Field {
                    id: pass
                    width: parent.width
                    implicitHeight: 48
                    secret: true
                    placeholder: "Password"
                    onAccepted: win.allow()
                    Keys.onEscapePressed: win.cancel()
                    Component.onCompleted: input.forceActiveFocus()
                    // The keyboard layout, inside the field at its end.
                    Label {
                        anchors.right: parent.right
                        anchors.rightMargin: 40
                        anchors.verticalCenter: parent.verticalCenter
                        text: Keyboard.currentShort
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Theme.subtext
                    }
                }
                // What is typed: one accent line, from the middle (ADR 0250).
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    height: 2
                    radius: 1
                    width: Math.min(1, pass.text.length / 14) * (parent.width - 24)
                    color: Theme.accent
                    Behavior on width {
                        NumberAnimation {
                            duration: Theme.reducedMotion ? 0 : 120
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                Layout.topMargin: -8
                visible: text !== ""
                text: win.flow ? PolkitAsk.note(win.flow.failed, win.flow.supplementaryMessage, win.flow.supplementaryIsError) : ""
                font.pixelSize: 12
                color: win.flow && (win.flow.failed || win.flow.supplementaryIsError) ? Theme.danger : Theme.subtext
                wrapMode: Text.WordWrap
                Accessible.role: Accessible.AlertMessage
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Item {
                    Layout.fillWidth: true
                }
                Button {
                    text: "Cancel"
                    onClicked: win.cancel()
                }
                Button {
                    text: "Allow"
                    primary: true
                    onClicked: win.allow()
                }
            }
        }
    }
}
