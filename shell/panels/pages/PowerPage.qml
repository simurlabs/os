import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.components

// The session: lock, sleep, hibernate, log out, restart, the firmware
// setup, shut down, each with its letter (L S H O R F P). Log out, restart,
// the firmware setup and shut down ask once more: press again. Hibernate
// shows only where logind says the machine can, the firmware setup only on
// UEFI where the firmware allows it (ADR 0218). The menu opens this panel
// with the button it chose already asking (Ui.powerAsk), so one more Enter
// does it. Battery and the power mode have their own panel (ADR 0187).
FocusScope {
    id: root
    property Item first: ({
            logout: logoutBtn,
            reboot: rebootBtn,
            firmware: firmwareBtn,
            poweroff: offBtn
        })[root.armed] || lockBtn
    property string armed: ""
    implicitHeight: col.implicitHeight

    readonly property var asks: ["logout", "reboot", "firmware", "poweroff"]
    // Audit UI-3: hyprlock itself (bin/lock), never only `loginctl
    // lock-session`, which locks nothing while hypridle is not up; Sleep and
    // Hibernate start only once the lock screen is up.
    readonly property var commands: ({
            lock: ["/usr/share/simurvan/bin/lock"],
            suspend: ["/usr/share/simurvan/bin/lock", "--suspend"],
            hibernate: ["/usr/share/simurvan/bin/lock", "--hibernate"],
            reboot: ["systemctl", "reboot"],
            poweroff: ["systemctl", "poweroff"]
        })

    Component.onCompleted: {
        if (root.asks.indexOf(Ui.powerAsk) >= 0 && (Ui.powerAsk !== "firmware" || System.canFirmwareSetup)) {
            root.armed = Ui.powerAsk;
            disarm.restart();
        }
        Ui.powerAsk = "";
    }

    function act(id) {
        if (id === "hibernate" && !System.canHibernate)
            return;
        if (id === "firmware" && !System.canFirmwareSetup)
            return;
        if (root.asks.indexOf(id) >= 0 && root.armed !== id) {
            root.armed = id;
            disarm.restart();
            return;
        }
        root.armed = "";
        if (id === "logout") {
            // ADR 0074: the cover fades in first, then Hyprland exits.
            Ui.logout();
            return;
        }
        Ui.close();
        if (id === "firmware")
            System.run("firmware-setup");
        else
            Quickshell.execDetached(root.commands[id]);
    }
    Timer {
        id: disarm
        interval: 4000
        onTriggered: root.armed = ""
    }

    Keys.onPressed: event => {
        Ui.key(event);
        const k = event.key;
        if (k === Qt.Key_L)
            root.act("lock");
        else if (k === Qt.Key_S)
            root.act("suspend");
        else if (k === Qt.Key_H && System.canHibernate)
            root.act("hibernate");
        else if (k === Qt.Key_O)
            root.act("logout");
        else if (k === Qt.Key_R)
            root.act("reboot");
        else if (k === Qt.Key_F && System.canFirmwareSetup)
            root.act("firmware");
        else if (k === Qt.Key_P)
            root.act("poweroff");
        else
            return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader {
            Layout.fillWidth: true
            title: "Power"
            onBack: Ui.back()
        }

        SectionTitle {
            Layout.fillWidth: true
            text: "Session"
        }
        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 8
            rowSpacing: 8
            Button {
                id: lockBtn
                Layout.fillWidth: true
                icon: "lock"
                text: "Lock"
                onClicked: root.act("lock")
            }
            Button {
                Layout.fillWidth: true
                icon: "moon"
                text: "Sleep"
                onClicked: root.act("suspend")
            }
            Button {
                visible: System.canHibernate
                Layout.fillWidth: true
                Layout.columnSpan: 2
                icon: "moon"
                text: "Hibernate"
                label: "Hibernate: save everything to disk and turn off"
                onClicked: root.act("hibernate")
            }
            Button {
                id: logoutBtn
                Layout.fillWidth: true
                icon: "log-out"
                text: root.armed === "logout" ? "Press again to log out" : "Log out"
                danger: root.armed === "logout"
                onClicked: root.act("logout")
            }
            Button {
                id: rebootBtn
                Layout.fillWidth: true
                icon: "rotate"
                text: root.armed === "reboot" ? "Press again to restart" : "Restart"
                danger: root.armed === "reboot"
                onClicked: root.act("reboot")
            }
            Button {
                id: firmwareBtn
                visible: System.canFirmwareSetup
                Layout.fillWidth: true
                Layout.columnSpan: 2
                icon: "settings"
                text: root.armed === "firmware" ? "Press again to restart into firmware setup" : "Restart into firmware setup"
                danger: root.armed === "firmware"
                onClicked: root.act("firmware")
            }
            Button {
                id: offBtn
                Layout.fillWidth: true
                Layout.columnSpan: 2
                icon: "power"
                text: root.armed === "poweroff" ? "Press again to shut down" : "Shut down"
                danger: true
                primary: false
                onClicked: root.act("poweroff")
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [[(System.canHibernate ? "L S H O R " : "L S O R ") + (System.canFirmwareSetup ? "F P" : "P"), "Choose"], ["Enter", root.armed !== "" ? "Do it" : "Choose"], ["Esc", "Close"]]
        }
    }
}
