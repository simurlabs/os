import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.components
import "../../services/About.js" as AboutText

// About (ADR 0218): the system and its version first, then this computer
// in plain rows (only what the machine says; nothing is guessed). C copies
// it all, to paste into a bug report; D runs the health check.
FocusScope {
    id: root
    property Item first: copyRow
    readonly property int preferredWidth: 440
    implicitHeight: col.implicitHeight
    readonly property var a: System.about

    Component.onCompleted: System.loadAbout()

    function copy() {
        Quickshell.execDetached(["wl-copy", "--", AboutText.text(root.a)]);
        copyRow.say("Copied");
    }

    Keys.onPressed: event => {
        if (event.key === Qt.Key_C) {
            root.copy();
            event.accepted = true;
        } else if (event.key === Qt.Key_D) {
            Ui.close();
            System.run("doctor");
            event.accepted = true;
        }
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 4

        PageHeader {
            Layout.fillWidth: true
            title: "About"
            onBack: Ui.back()
        }

        // The answer first.
        Column {
            Layout.fillWidth: true
            Layout.topMargin: 8
            Layout.bottomMargin: 8
            spacing: 2
            Label {
                width: parent.width
                text: root.a.system ? root.a.system + (root.a.version ? " " + root.a.version : "") : (System.aboutLoaded ? "Simurvan" : "Reading this computer")
                font.pixelSize: Math.round(24 * Appearance.textScale)
                strong: true
            }
            Label {
                width: parent.width
                visible: text !== ""
                text: root.a.build ? "Built " + root.a.build : ""
                small: true
                color: Theme.muted
            }
        }

        Repeater {
            model: AboutText.rows(root.a)
            delegate: Item {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 30
                Label {
                    id: k
                    anchors.left: parent.left
                    anchors.leftMargin: 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: 104
                    text: modelData[0]
                    color: Theme.muted
                }
                Label {
                    anchors.left: k.right
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData[1]
                    horizontalAlignment: Text.AlignRight
                }
            }
        }

        Item {
            Layout.fillWidth: true
            implicitHeight: 8
        }

        PanelRow {
            id: copyRow
            Layout.fillWidth: true
            icon: "clipboard"
            title: "Copy details"
            value: "C"
            onActivated: root.copy()
        }
        PanelRow {
            Layout.fillWidth: true
            icon: "heart"
            title: "Health check"
            value: "D"
            onActivated: {
                Ui.close();
                System.run("doctor");
            }
        }
    }
}
