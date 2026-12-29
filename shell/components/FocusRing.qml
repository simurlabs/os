import QtQuick
import qs.services

// The keys' light on a control (ADR 0346, 0367): the pointer's own soft
// glass, under the control's content, only while the keys have the light.
// No ring and no line: a control the keys are on looks as it does under
// the pointer, and a click (which also gives focus) shows nothing.
Rectangle {
    property Item target: parent
    anchors.fill: parent
    z: -1
    radius: target && target.radius !== undefined ? target.radius : Theme.radiusSmall
    color: Theme.cursorFill
    visible: !!target && target.activeFocus && Ui.keysShown
}
