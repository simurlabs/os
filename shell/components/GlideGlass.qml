import QtQuick
import qs.services

// ADR 0299: one glass for a whole list, gliding to the row under the
// pointer instead of one glass per row. Lit from above as a row's glass,
// with the shell's still light under the pointer (ADR 0298). It moves on
// the render thread (a YAnimator), comes in where it is wanted rather
// than sliding in from where it last was, and with reduced motion it
// simply stands on the row.
Rectangle {
    id: root
    // The row's Feel it stands on, or null; set by the list.
    property Item target: null
    // Where it stands, in its parent's coordinates.
    property rect at: Qt.rect(0, 0, 0, 0)
    readonly property bool shown: target !== null
    // It glides only between rows; arriving, it is simply there.
    property bool gliding: false
    // Once it stands on its first row, the next rows are glided to.
    onShownChanged: {
        gliding = false;
        if (shown)
            Qt.callLater(() => root.gliding = root.shown);
    }

    // A pixel inside the row (ADR 0372), so the list's clip never cuts
    // its edges: a closed box at any scale, as a row's own glass.
    x: at.x + 1
    y: at.y + 1
    width: Math.max(0, at.width - 2)
    height: Math.max(0, at.height - 2)
    radius: Theme.radiusSmall
    color: Theme.glassHover
    border.width: 1
    border.color: Theme.glassEdge
    // ADR 0346: one light at a time; a key that moves takes it.
    opacity: shown && !Ui.keysShown ? 1 : 0
    Behavior on y {
        enabled: root.gliding && !Theme.reducedMotion
        YAnimator {
            duration: Theme.glide
            easing.type: Easing.OutCubic
        }
    }
    Behavior on opacity {
        // With reduced motion it is simply there: an animator of no
        // length can leave the glass unseen.
        enabled: !Theme.reducedMotion
        OpacityAnimator {
            duration: root.shown ? Theme.glassIn : Theme.glassOut
        }
    }

    // Lit from above: a fine line fading to the ends.
    Rectangle {
        anchors.top: parent.top
        anchors.topMargin: 1
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - 2 * Theme.radiusSmall
        height: 1
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0
                color: "transparent"
            }
            GradientStop {
                position: 0.5
                color: Theme.glassSheen
            }
            GradientStop {
                position: 1
                color: "transparent"
            }
        }
    }
    // The light under the pointer, built only while the glass is shown.
    Item {
        anchors.fill: parent
        anchors.margins: 1
        clip: true
        Loader {
            active: root.shown && root.target && root.target.hovered && !Theme.reducedMotion
            sourceComponent: Light {
                tint: Theme.text
                size: 180
                strength: 0.10
                drift: 0
                period: 0
                // The pointer on the row, less the glass's inset and the
                // light's own margin (1 px each): centred on the pointer.
                cx: root.target ? root.target.pointer.x - 2 : 0
                cy: root.target ? root.target.pointer.y - 2 : 0
            }
        }
    }
}
