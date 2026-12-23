import QtQuick
import QtQuick.Layouts
import qs.services

// ADR 0290: a hairline between a panel's parts: one device pixel in the
// border's colour, fading out at both ends so it divides without boxing.
Item {
    id: root
    Layout.fillWidth: true
    Layout.topMargin: 10
    Layout.bottomMargin: 2
    implicitHeight: 1
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0
                color: Qt.alpha(Theme.border, 0)
            }
            GradientStop {
                position: 0.12
                color: Qt.lighter(Theme.border, Theme.dark ? 1.3 : 0.92)
            }
            GradientStop {
                position: 0.88
                color: Qt.lighter(Theme.border, Theme.dark ? 1.3 : 0.92)
            }
            GradientStop {
                position: 1
                color: Qt.alpha(Theme.border, 0)
            }
        }
    }
}
