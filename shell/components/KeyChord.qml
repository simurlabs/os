import QtQuick
import qs.services
import "../services/KeysLogic.js" as KeysLogic

// A key chord as keycaps (ADR 0187, readable since ADR 0229): always in
// the order it is said, SUPER first, then Ctrl, Alt, Shift and the key
// (KeysLogic.caps). SUPER is a line symbol of the theme, every other key
// its short name: Ctrl, Shift, Enter, Esc. One component for the Keys
// panel, the bar's tips and the menu's rows; `large` for the keys the
// Keys panel opens on and its answer.
Row {
    id: root
    property var keys: []
    property bool quiet: false
    property bool large: false
    // The colour of the letters (the selected row lights them).
    property color ink: Theme.text
    readonly property var capList: KeysLogic.caps(root.keys)
    readonly property int capHeight: large ? 36 : 24
    spacing: large ? 6 : 4
    Accessible.role: Accessible.StaticText
    Accessible.name: KeysLogic.said(root.keys)

    Repeater {
        model: root.capList
        Rectangle {
            id: cap
            required property var modelData
            width: Math.round(Math.max(root.capHeight, (modelData.super ? sym.width : word.implicitWidth) + (root.large ? 22 : 14)))
            height: root.capHeight
            radius: Theme.radiusControl
            color: root.quiet ? "transparent" : Theme.raised
            border.color: Theme.border
            border.width: Theme.borderWidth
            // The cap's lower edge, a little deeper: it reads as a key.
            Rectangle {
                visible: !root.quiet
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: parent.radius
                anchors.rightMargin: parent.radius
                height: Theme.borderWidth
                color: Theme.border
            }
            Icon {
                id: sym
                visible: cap.modelData.super
                // Whole pixels, so every diamond is drawn the same.
                x: Math.round((cap.width - width) / 2)
                y: Math.round((cap.height - height) / 2)
                name: "super"
                size: root.large ? 22 : 16
                weight: 2
                color: root.ink
            }
            Text {
                id: word
                visible: !cap.modelData.super
                anchors.centerIn: parent
                text: cap.modelData.label
                font.family: Theme.font
                font.pixelSize: Math.round((root.large ? 17 : 12) * Appearance.textScale)
                font.weight: Font.DemiBold
                color: root.ink
            }
        }
    }
}
