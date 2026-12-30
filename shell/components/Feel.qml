import QtQuick
import qs.services

// How a panel row answers (ADR 0200, 0298). It sits behind the row's
// content and gives every row the same answers, so a person never wonders
// what happened:
//  - under the pointer: glass (ADR 0298), the text's colour at 7 % with a
//    1 px edge, lit from above by a finer line, and a soft light that
//    follows the pointer across the row;
//  - pressed: the glass a little deeper;
//  - chosen by the keys: the same glass as the pointer's, shown only
//    while the pointer rests (ADR 0346: one light at a time);
//  - busy: a short line running along the row's foot while the system
//    works (connecting, pairing), so waiting is never silent;
//  - armed: a red fill when a second press would undo something.
// The glass arrives quickly and leaves softly; none with reduced motion.
Item {
    id: root
    property bool selected: false
    // A state that stays lit whatever has the light (a row held open).
    property bool held: false
    // ADR 0346: one light at a time. The keys' cursor shows only while the
    // keys have the light; a real pointer move hands it to the pointer.
    readonly property bool keyed: (selected && Ui.keysShown) || held
    property bool busy: false
    property bool armed: false
    // Kept for rows that set it (ADR 0297); every row wears the glass now.
    property bool ring: true
    readonly property bool hovered: hover.hovered
    // ADR 0299: in a list that glides, the list's one glass answers the
    // pointer; this row only tells it where to go.
    readonly property Item list: {
        for (let p = parent; p; p = p.parent)
            if (p.glideTo !== undefined)
                return p.glide ? p : null;
        return null;
    }
    onHoveredChanged: if (list) {
        if (hovered)
            list.glideTo(root);
        else
            list.glideAway(root);
    }
    // Where the pointer is on the row, for the list's glass to light.
    readonly property point pointer: hover.point.position
    readonly property bool lit: hovered && !armed && !list && !Ui.keysShown
    anchors.fill: parent
    anchors.leftMargin: -Theme.rowBleed
    anchors.rightMargin: -Theme.rowBleed
    z: -1

    HoverHandler {
        id: hover
        onPointChanged: if (hovered)
            Ui.pointerMoved(hover.point.scenePosition)
    }
    TapHandler {
        id: press
        gesturePolicy: TapHandler.WithinBounds
        grabPermissions: PointerHandler.ApprovesTakeOverByAnything
    }

    Rectangle {
        id: glass
        objectName: "rowGlass"
        anchors.fill: parent
        // A pixel inside the row (ADR 0372): a row as wide as its list
        // would have its edges cut by the list's clip, an open box at a
        // fractional scale; inside, all four edges are drawn.
        anchors.margins: 1
        // Softly rounded inside the square panel (ADR 0246).
        radius: Theme.radiusSmall
        color: root.armed ? Theme.dangerSoft : root.keyed ? Theme.cursorFill : root.list && root.hovered && !Ui.keysShown && press.pressed ? Theme.glassHover : root.lit && press.pressed ? Theme.glassPressed : root.lit ? Theme.glassHover : "transparent"
        border.width: root.armed ? 0 : 1
        border.color: root.keyed ? Theme.cursorEdge : root.lit ? Theme.glassEdge : "transparent"
        Behavior on color {
            ColorAnimation {
                duration: root.lit || root.keyed ? Theme.glassIn : Theme.glassOut
            }
        }
        Behavior on border.color {
            ColorAnimation {
                duration: root.lit || root.keyed ? Theme.glassIn : Theme.glassOut
            }
        }
    }
    // Lit from above: a finer line just inside the top edge, fading out
    // toward the ends.
    Rectangle {
        anchors.top: parent.top
        anchors.topMargin: 2
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - 2 * Theme.radiusSmall
        height: 1
        opacity: (root.lit || root.keyed) ? 1 : 0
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
        Behavior on opacity {
            OpacityAnimator {
                duration: (root.lit || root.keyed) ? Theme.glassIn : Theme.glassOut
            }
        }
    }
    // The light that follows the pointer: a soft round glow, clipped to
    // the row.
    Item {
        anchors.fill: parent
        anchors.margins: 1
        clip: true
        opacity: root.lit && !root.keyed && !Theme.reducedMotion ? 1 : 0
        Behavior on opacity {
            OpacityAnimator {
                duration: root.lit ? Theme.glassIn : Theme.glassOut
            }
        }
        // ADR 0298: the shell's own radial light (Light.qml), still,
        // centred on the pointer; built only for the row under the
        // pointer, so a list of rows costs nothing at rest.
        Loader {
            active: root.lit && !Theme.reducedMotion
            sourceComponent: Light {
                tint: Theme.text
                size: 180
                strength: 0.10
                drift: 0
                period: 0
                cx: hover.point.position.x - 1
                cy: hover.point.position.y - 1
            }
        }
    }

    // Working: a quarter-wide line crossing the foot, again and again.
    Rectangle {
        id: run
        visible: root.busy
        anchors.bottom: parent.bottom
        width: parent.width / 4
        height: 2
        color: Theme.accent
        x: 0
        XAnimator on x {
            running: root.busy && !Theme.reducedMotion
            loops: Animation.Infinite
            from: -run.width
            to: root.width
            duration: 900
        }
    }
}
