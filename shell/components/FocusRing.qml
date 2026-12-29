import QtQuick
import qs.services

// The keys' light on a control (ADR 0346, 0367): the pointer's own soft
// glass, only while the keys have the light. No ring and no line: a
// control the keys are on looks as it does under the pointer, and a click
// (which also gives focus) shows nothing. Each control declares it before
// its content, so it lies over the control's own fill and under its words
// and icons; no z of its own (a negative z would draw it under the
// parent's fill, where a filled Button hid it: Greptile on #427).
Rectangle {
    property Item target: parent
    anchors.fill: parent
    radius: target && target.radius !== undefined ? target.radius : Theme.radiusSmall
    color: Theme.cursorFill
    visible: !!target && target.activeFocus && Ui.keysShown
}
