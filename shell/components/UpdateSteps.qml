import QtQuick
import QtQuick.Layouts
import qs.services
import "../services/UpdateLogic.js" as Fmt

// The update's four steps as a path (ADR 0338), in its window and its
// panel: each a node with its mark and name, joined by a line that fills
// as the update goes. Done: a filled node with a tick; now: the accent
// ring, breathing; to come: quiet.
Item {
    id: root
    property string step: ""       // the update's step, as its progress line names it
    property bool running: true    // the breathing runs only while shown
    implicitHeight: steps.implicitHeight
    implicitWidth: steps.implicitWidth

    RowLayout {
        id: steps
        anchors.left: parent.left
        anchors.right: parent.right
        spacing: 0
        readonly property int now: Math.max(0, Fmt.stepIndex(root.step) - 1)
        Repeater {
            model: [
                {
                    name: "Download",
                    icon: "download"
                },
                {
                    name: "Snapshot",
                    icon: "history"
                },
                {
                    name: "Install",
                    icon: "layers"
                },
                {
                    name: "Check",
                    icon: "shield"
                }
            ]
            RowLayout {
                id: stepItem
                required property var modelData
                required property int index
                readonly property bool done: index < steps.now
                readonly property bool current: index === steps.now
                Layout.fillWidth: index < 3
                spacing: 8
                Rectangle {
                    id: node
                    implicitWidth: 26
                    implicitHeight: 26
                    radius: width / 2
                    color: stepItem.done ? Theme.accent : stepItem.current ? Theme.accentSoft : "transparent"
                    border.width: stepItem.done ? 0 : 1.5
                    border.color: stepItem.current ? Theme.accent : Theme.border
                    Icon {
                        anchors.centerIn: parent
                        name: stepItem.done ? "check" : stepItem.modelData.icon
                        size: 13
                        color: stepItem.done ? Theme.accentInk : stepItem.current ? Theme.accent : Theme.muted
                    }
                    SequentialAnimation on scale {
                        running: stepItem.current && root.running && !Theme.reducedMotion
                        loops: Animation.Infinite
                        NumberAnimation {
                            to: 1.08
                            duration: 700
                            easing.type: Easing.InOutSine
                        }
                        NumberAnimation {
                            to: 1
                            duration: 700
                            easing.type: Easing.InOutSine
                        }
                    }
                }
                Label {
                    text: stepItem.modelData.name
                    small: true
                    strong: stepItem.current
                    color: stepItem.current ? Theme.text : stepItem.done ? Theme.subtext : Theme.muted
                }
                // The line to the next step.
                Rectangle {
                    visible: stepItem.index < 3
                    Layout.fillWidth: true
                    Layout.leftMargin: 4
                    Layout.rightMargin: 10
                    implicitHeight: 2
                    radius: height / 2
                    color: Theme.border
                    Rectangle {
                        height: parent.height
                        radius: parent.radius
                        width: stepItem.done ? parent.width : 0
                        color: Theme.accent
                        Behavior on width {
                            NumberAnimation {
                                duration: Theme.motionSlow
                                easing.type: Theme.curve
                            }
                        }
                    }
                }
            }
        }
    }
}
