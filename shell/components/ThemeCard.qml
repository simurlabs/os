import QtQuick
import qs.services

// One theme as a small desktop (ADR 0251): its picture or its base colour,
// two windows on its surface, the one in front edged in its accent, and
// its bar. Drawn in the theme's own colours, never the shell's, so a card
// shows the theme whatever is worn around it. Square, like every window.
Item {
    id: root
    required property var theme
    property bool chosen: false
    signal picked
    signal kept

    readonly property var c: theme.colors || ({})
    implicitWidth: 264
    implicitHeight: 165

    Accessible.role: Accessible.RadioButton
    Accessible.name: "Theme: " + (theme.display_name || "")
    Accessible.checked: chosen

    // The chosen card's ring, outside the card so the picture stays whole.
    Rectangle {
        anchors.fill: desk
        anchors.margins: -5
        color: "transparent"
        border.color: Theme.accent
        border.width: 2
        opacity: root.chosen ? 1 : 0
        Behavior on opacity {
            OpacityAnimator {
                duration: Theme.motionFast
            }
        }
    }

    Rectangle {
        id: desk
        anchors.fill: parent
        color: root.c.base || "transparent"
        border.color: root.c.border || "transparent"
        border.width: 1
        clip: true

        Image {
            anchors.fill: parent
            anchors.margins: 1
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize.width: 528
            visible: status === Image.Ready
            source: root.theme.wallpaper ? "file://" + root.theme.wallpaper : ""
        }

        // The window behind.
        Rectangle {
            x: parent.width * 0.42
            y: 16
            width: parent.width * 0.5
            height: parent.height * 0.52
            color: root.c.surface || "transparent"
            border.color: root.c.border || "transparent"
            border.width: 1
            Column {
                x: 10
                y: 12
                spacing: 6
                Repeater {
                    model: 3
                    Rectangle {
                        required property int index
                        width: [70, 50, 60][index]
                        height: 4
                        color: root.c.raised || "transparent"
                    }
                }
            }
        }
        // The window in front, edged in the accent.
        Rectangle {
            x: 14
            y: 30
            width: parent.width * 0.52
            height: parent.height * 0.56
            color: root.c.surface || "transparent"
            border.color: root.c.accent || "transparent"
            border.width: 2
            Rectangle {
                x: 12
                y: 14
                width: parent.width * 0.6
                height: 6
                color: root.c.text || "transparent"
                opacity: 0.9
            }
            Rectangle {
                x: 12
                y: 26
                width: parent.width * 0.42
                height: 4
                color: root.c.muted || "transparent"
            }
            Rectangle {
                x: 12
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 12
                width: 34
                height: 12
                color: root.c.accent || "transparent"
            }
        }
        // The bar.
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.margins: 1
            height: 14
            color: root.c.surface || "transparent"
            Row {
                anchors.verticalCenter: parent.verticalCenter
                x: 8
                spacing: 4
                Repeater {
                    model: 4
                    Rectangle {
                        required property int index
                        width: 6
                        height: 6
                        color: index === 0 ? (root.c.accent || "transparent") : (root.c.raised || "transparent")
                    }
                }
            }
            Rectangle {
                anchors.right: parent.right
                anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                width: 22
                height: 4
                color: root.c.muted || "transparent"
            }
        }
    }

    MouseArea {
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onClicked: root.picked()
        onDoubleClicked: root.kept()
    }
}
