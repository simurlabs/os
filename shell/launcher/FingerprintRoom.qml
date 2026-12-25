import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The Fingerprint room (ADR 0325): the menu's System › Fingerprint, shown
// only on a machine with a reader. The desktop stays in view, veiled, as
// in the Themes room (ADR 0251); one print in the middle. Each part of the
// finger the person lays on the reader lights that part of the print in
// the accent; the part to lay next glows softly, and the words under it
// say which part and how. Once the whole print is read: Read again and
// Set. Esc leaves and keeps nothing; Enter sets; R reads again.
//
// Made once per screen and only shown, like the Themes room.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.fingerprintOpen && onThisScreen
    readonly property bool wrong: Fingerprint.state === "retry" || Fingerprint.state === "failed" || Fingerprint.state === "kept"

    visible: true
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }
    mask: open ? null : closedMask
    Region {
        id: closedMask
    }
    WlrLayershell.namespace: "simurvan-fingerprint"
    WlrLayershell.layer: open ? WlrLayer.Overlay : WlrLayer.Background
    WlrLayershell.keyboardFocus: open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    onOpenChanged: {
        if (open) {
            if (Theme.reducedMotion) {
                stage.opacity = 1;
                veil.opacity = 1;
            } else
                arrive.restart();
            Qt.callLater(() => keys.forceActiveFocus());
        } else {
            stage.opacity = 0;
            veil.opacity = 0;
        }
    }
    ParallelAnimation {
        id: arrive
        OpacityAnimator {
            target: veil
            from: 0.4
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
        OpacityAnimator {
            target: stage
            from: 0.2
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
        ScaleAnimator {
            target: stage
            from: 0.98
            to: 1
            duration: Theme.motionSlow
            easing.type: Theme.curve
        }
    }

    // The veil: the desktop stays in view, darker than the Themes room's
    // so the print's light carries.
    Rectangle {
        id: veil
        anchors.fill: parent
        visible: win.open
        opacity: 0
        color: Qt.rgba(Theme.base.r, Theme.base.g, Theme.base.b, Theme.dark ? 0.78 : 0.72)
    }

    FocusScope {
        id: keys
        anchors.fill: parent
        visible: win.open
        focus: win.open

        Keys.onEscapePressed: Fingerprint.cancel()
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                Fingerprint.set();
            } else if (event.key === Qt.Key_R) {
                Fingerprint.again();
            } else {
                return;
            }
            event.accepted = true;
        }

        Item {
            id: stage
            anchors.fill: parent
            opacity: 0

            // The print, its words and, once read, the two buttons, as one
            // column in the middle; the print is drawn smaller on a short
            // screen so the column always fits.
            Column {
                id: middle
                anchors.centerIn: parent
                spacing: 0
                readonly property real fit: Math.min(1, Math.max(0.55, (win.height - 330) / printView.implicitHeight))

                Item {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: printView.implicitWidth * middle.fit
                    height: printView.implicitHeight * middle.fit

                    // A soft glow under the print, in the accent, growing as
                    // it is read; the danger colour after a touch not used.
                    Shape {
                        anchors.centerIn: parent
                        width: 420 * middle.fit
                        height: 420 * middle.fit
                        layer.enabled: true
                        layer.samples: 4
                        ShapePath {
                            strokeColor: "transparent"
                            fillGradient: RadialGradient {
                                centerX: 210 * middle.fit
                                centerY: 210 * middle.fit
                                centerRadius: 210 * middle.fit
                                focalX: 210 * middle.fit
                                focalY: 210 * middle.fit
                                GradientStop {
                                    position: 0
                                    color: Qt.alpha(win.wrong ? Theme.danger : Theme.accent, win.wrong ? 0.2 : 0.06 + 0.032 * Fingerprint.partsRead)
                                }
                                GradientStop {
                                    position: 1
                                    color: "transparent"
                                }
                            }
                            PathAngleArc {
                                centerX: 210 * middle.fit
                                centerY: 210 * middle.fit
                                radiusX: 210 * middle.fit
                                radiusY: 210 * middle.fit
                                sweepAngle: 360
                            }
                        }
                    }
                    FingerprintPrint {
                        id: printView
                        anchors.centerIn: parent
                        scale: middle.fit
                        read: Fingerprint.partsRead
                        next: Fingerprint.nextPart
                        wrong: win.wrong
                    }
                }
                Item {
                    width: 1
                    height: 48 * middle.fit
                }
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Fingerprint.lines[0]
                    font.pixelSize: Math.round(30 * Appearance.textScale)
                    font.weight: Font.Medium
                    color: win.wrong ? Theme.danger : Theme.text
                }
                Item {
                    width: 1
                    height: 10
                }
                Label {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Fingerprint.lines[1]
                    font.pixelSize: Math.round(14 * Appearance.textScale)
                    color: Theme.subtext
                }
                Item {
                    width: 1
                    height: 36
                }
                // Once the whole print is read: Read again and Set, side by
                // side; after a reader that stopped, Read again alone. The
                // row keeps its place before then, so nothing moves.
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 10
                    opacity: Fingerprint.canAgain ? 1 : 0
                    enabled: opacity > 0
                    Behavior on opacity {
                        enabled: !Theme.reducedMotion
                        NumberAnimation {
                            duration: Theme.motionFast
                        }
                    }
                    Button {
                        text: "Read again"
                        implicitWidth: 132
                        implicitHeight: 40
                        onClicked: Fingerprint.again()
                    }
                    Button {
                        text: "Set"
                        primary: true
                        implicitWidth: 132
                        implicitHeight: 40
                        visible: Fingerprint.canSet
                        onClicked: Fingerprint.set()
                    }
                }
            }

            Label {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 48
                text: Fingerprint.canSet ? "Enter to set    R to read again    Esc to leave" : Fingerprint.canAgain ? "R to read again    Esc to leave" : Fingerprint.state === "removing" ? "" : "Esc to leave"
                font.pixelSize: Math.round(13 * Appearance.textScale)
                color: Theme.muted
            }
        }
    }
}
