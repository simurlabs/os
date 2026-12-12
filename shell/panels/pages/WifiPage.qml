import QtQuick
import QtQuick.Layouts
import qs.services
import qs.components

// Wi-Fi: the radio, every network in range, and the password prompt.
// R rescans. Delete forgets a saved network. Ctrl+H shows the password.
FocusScope {
    id: root
    property Item first: Ui.wifiTarget !== "" ? (hidden ? ssidField.input : passField.input) : radio
    property bool hidden: false
    implicitHeight: col.implicitHeight

    Component.onCompleted: Status.scan(true)
    // A network chosen in the list asks for its password right here.
    Connections {
        target: Ui
        function onWifiTargetChanged() {
            if (Ui.wifiTarget !== "") Qt.callLater(() => passField.input.forceActiveFocus());
        }
    }
    Component.onDestruction: Ui.wifiTarget = ""

    Keys.onPressed: event => {
        if (event.key === Qt.Key_R && !(passField.input.activeFocus || ssidField.input.activeFocus)) {
            Status.scan(true); event.accepted = true;
        } else if (event.key === Qt.Key_Escape && Ui.wifiTarget !== "") {
            cancel(); event.accepted = true;
        }
    }

    function cancel() {
        Ui.wifiTarget = "";
        root.hidden = false;
        passField.text = "";
        ssidField.text = "";
        radio.forceActiveFocus();
    }
    function submit() {
        const ssid = root.hidden ? ssidField.text.trim() : Ui.wifiTarget;
        if (ssid === "") return;
        // An empty field is no password: an open hidden network takes none,
        // and Status.connect pipes any string, even "" (audit UI-11).
        Status.connect(ssid, passField.text !== "" ? passField.text : undefined);
        passField.text = "";      // never kept in the UI
        Ui.wifiTarget = "";
        root.hidden = false;
        radio.forceActiveFocus();
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader {
            Layout.fillWidth: true
            title: "Wi-Fi"
            onBack: Ui.back()
            Item {
                width: 28; height: 28
                Accessible.role: Accessible.Button
                Accessible.name: "Scan for networks"
                Accessible.onPressAction: Status.scan(true)
                Icon { anchors.centerIn: parent; name: "refresh"; size: 18; color: Status.scanning ? Theme.accent : Theme.subtext }
                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Status.scan(true) }
            }
            Toggle {
                id: radio
                label: "Wi-Fi"
                on: Status.wifi !== null && Status.wifi.enabled
                onToggled: Status.setWifi(!on)
            }
        }

        // Password prompt
        Rectangle {
            Layout.fillWidth: true
            visible: Ui.wifiTarget !== "" || root.hidden
            implicitHeight: prompt.implicitHeight + 24
            radius: Theme.radiusControl
            color: Theme.accentSoft
            ColumnLayout {
                id: prompt
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 12
                spacing: 8
                Label {
                    Layout.fillWidth: true
                    text: root.hidden ? "Connect to a hidden network" : ("Password for " + Ui.wifiTarget)
                    strong: true
                }
                Field {
                    id: ssidField
                    Layout.fillWidth: true
                    visible: root.hidden
                    placeholder: "Network name"
                    onAccepted: passField.input.forceActiveFocus()
                }
                Field {
                    id: passField
                    Layout.fillWidth: true
                    secret: true
                    placeholder: "Password"
                    onAccepted: root.submit()
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Item { Layout.fillWidth: true }
                    Button { text: "Cancel"; onClicked: root.cancel() }
                    Button { text: "Connect"; primary: true; onClicked: root.submit() }
                }
            }
        }

        Label {
            Layout.fillWidth: true
            visible: Status.wifiError !== ""
            text: Status.wifiError
            color: Theme.danger
            wrapMode: Text.Wrap
            elide: Text.ElideNone
        }

        SectionTitle {
            Layout.fillWidth: true
            visible: Status.wifi !== null && Status.wifi.enabled
            text: "Networks"
            note: Status.scanning ? "Scanning…" : (Status.networks.length + " found")
        }
        ScrollList {
            Layout.fillWidth: true
            maxHeight: 330
            visible: Status.wifi !== null && Status.wifi.enabled
            Repeater {
                model: Status.networks
                WifiRow { width: parent ? parent.width : 0 }
            }
            ListRow {
                width: parent ? parent.width : 0
                title: "Hidden network…"
                leading: Component { Icon { name: "plus"; color: Theme.subtext } }
                onActivated: {
                    root.hidden = true;
                    Ui.wifiTarget = "";
                    ssidField.input.forceActiveFocus();
                }
            }
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi !== null && !Status.wifi.enabled
            text: "Wi-Fi is off. Space turns it on."
            color: Theme.muted
        }
        Label {
            Layout.fillWidth: true
            visible: Status.wifi === null
            text: "No Wi-Fi device found."
            color: Theme.muted
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["Enter", "Connect"], ["R", "Rescan"], ["Del", "Forget"], ["Esc", "Back"]]
        }
    }
}
