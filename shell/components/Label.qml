import QtQuick
import qs.services

// Text in the shell's type. Untrusted strings (network and device names)
// are always plain text.
Text {
    property bool strong: false
    property bool small: false
    color: Theme.text
    font.family: Theme.font
    font.pixelSize: Math.round((small ? 12 : 14) * Appearance.textScale)
    font.weight: strong ? Font.DemiBold : Font.Normal
    textFormat: Text.PlainText
    elide: Text.ElideRight
    verticalAlignment: Text.AlignVCenter
}
