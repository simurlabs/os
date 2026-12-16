import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.services
import qs.components

// The session: lock, sleep, log out, restart, shut down, each with its
// letter (L S O R P). Log out, restart and shut down ask once more: press
// again. Battery and the power profile have their own panel (ADR 0187).
FocusScope {
    id: root
    property Item first: lockBtn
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

    Keys.onPressed: event => {
        const k = event.key;
        if (k === Qt.Key_L) root.act("lock", ["/usr/share/simurvan/bin/lock"]);
        else if (k === Qt.Key_S) root.act("suspend", ["/usr/share/simurvan/bin/lock", "--suspend"]);
        else if (k === Qt.Key_O) root.act("logout", ["hyprctl", "dispatch", "hl.dsp.exit()"]);
        else if (k === Qt.Key_R) root.act("reboot", ["systemctl", "reboot"]);
        else if (k === Qt.Key_P) root.act("poweroff", ["systemctl", "poweroff"]);
        else return;
        event.accepted = true;
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 8

        PageHeader { Layout.fillWidth: true; title: "Power"; onBack: Ui.back() }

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
            hints: [["L S O R P", "Choose"], ["Enter", "Choose"], ["Esc", "Close"]]
        }
    }
}
