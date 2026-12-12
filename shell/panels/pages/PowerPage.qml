import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.components

// Battery, power profile and the session: lock, sleep, log out, restart,
// shut down. Log out, restart and shut down ask once more: press again.
FocusScope {
    id: root
    property Item first: Status.powerProfile !== null ? profile : lockBtn
    property string armed: ""
    implicitHeight: col.implicitHeight

    function act(id, cmd) {
        const asks = id === "logout" || id === "reboot" || id === "poweroff";
        if (asks && root.armed !== id) { root.armed = id; disarm.restart(); return; }
        root.armed = "";
        if (id === "logout") {
            // ADR 0074: the cover fades in first, then Hyprland exits.
            Ui.logout();
            return;
        }
        Ui.close();
        Quickshell.execDetached(cmd);
    }
    Timer { id: disarm; interval: 4000; onTriggered: root.armed = "" }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Power"; onBack: Ui.back() }

        RowLayout {
            Layout.fillWidth: true
            visible: Status.battery !== null
            spacing: 12
            BatteryIcon {
                size: 28
                percent: Status.battery ? Status.battery.percent : 0
                charging: Status.battery !== null && Status.battery.state === "charging"
                color: Status.battery && Status.battery.low ? Theme.danger : Theme.text
                boltColor: Theme.success
            }
            Column {
                Layout.fillWidth: true
                Label { text: (Status.battery ? Status.battery.percent : 0) + "%"; strong: true; font.pixelSize: 20 }
                Label {
                    text: Status.battery ? [Format.batteryState(Status.battery), Format.batteryNote(Status.battery)].filter(s => s !== "").join(" · ") : ""
                    small: true
                    color: Theme.muted
                }
            }
        }

        SectionTitle { Layout.fillWidth: true; text: "Power profile"; visible: Status.powerProfile !== null }
        Segmented {
            id: profile
            Layout.fillWidth: true
            visible: Status.powerProfile !== null
            label: "Power profile"
            options: Format.profiles
            current: Status.powerProfile || ""
            onChosen: id => Status.setProfile(id)
        }

        SectionTitle { Layout.fillWidth: true; text: "Session" }
        GridLayout {
            Layout.fillWidth: true
            columns: 2
            columnSpacing: 8
            rowSpacing: 8
            // Audit UI-3: hyprlock itself (bin/lock), never only `loginctl
            // lock-session`, which locks nothing while hypridle is not up;
            // Sleep suspends only once the lock screen is up.
            Button { id: lockBtn; Layout.fillWidth: true; icon: "lock"; text: "Lock"; onClicked: root.act("lock", ["/usr/share/simurvan/bin/lock"]) }
            Button { Layout.fillWidth: true; icon: "moon"; text: "Sleep"; onClicked: root.act("suspend", ["/usr/share/simurvan/bin/lock", "--suspend"]) }
            Button {
                Layout.fillWidth: true; icon: "log-out"
                text: root.armed === "logout" ? "Press again to log out" : "Log out"
                danger: root.armed === "logout"
                onClicked: root.act("logout", ["hyprctl", "dispatch", "hl.dsp.exit()"])
            }
            Button {
                Layout.fillWidth: true; icon: "rotate"
                text: root.armed === "reboot" ? "Press again to restart" : "Restart"
                danger: root.armed === "reboot"
                onClicked: root.act("reboot", ["systemctl", "reboot"])
            }
            Button {
                Layout.fillWidth: true; Layout.columnSpan: 2; icon: "power"
                text: root.armed === "poweroff" ? "Press again to shut down" : "Shut down"
                danger: true
                primary: false
                onClicked: root.act("poweroff", ["systemctl", "poweroff"])
            }
        }

        KeyHints {
            Layout.fillWidth: true
            Layout.topMargin: 4
            hints: [["←→", "Profile"], ["Enter", "Choose"], ["Esc", "Back"]]
        }
    }
}
