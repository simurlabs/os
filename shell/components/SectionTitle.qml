import QtQuick
import qs.services

// A small heading in sentence case, with an optional note on the right
// (ADR 0246: no capitals and no letter spacing, as the menu's sections).
Item {
    property string text: ""
    property string note: ""
    implicitHeight: 28
    Label {
        anchors.left: parent.left
        anchors.leftMargin: 2
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 4
        text: parent.text
        font.pixelSize: Math.round(13 * Appearance.textScale)
        strong: true
        color: Theme.subtext
    }
    Label {
        anchors.right: parent.right
        anchors.rightMargin: 2
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 4
        text: parent.note
        small: true
        font.features: {
            "tnum": 1
        }
        color: Theme.muted
    }
}
