import QtQuick
import qs.services

// One Wi-Fi network. Enter connects: saved and open networks at once,
// others ask for the password on the Wi-Fi page. On the network in use,
// Enter does nothing; Delete forgets a saved one.
ListRow {
    id: row
    required property var modelData
    readonly property var net: modelData

    title: net.ssid
    current: net.active
    busy: Status.wifiBusy === net.ssid
    detail: net.active ? "Connected" : Format.security(net)
    trailingIcon: net.active ? "check" : (net.security === "open" ? "" : "lock")
    leading: Component {
        WifiIcon {
            level: row.net.signal >= 67 ? 3 : row.net.signal >= 34 ? 2 : 1
            color: row.net.active ? Theme.accent : Theme.subtext
        }
    }
    onActivated: {
        if (net.active) return;
        // Saved and open networks connect at once. WEP needs no prompt:
        // simurvan refuses it with a clear reason, which the page shows. An
        // enterprise network asks for its user name and password right on
        // the Wi-Fi page (ADR 0187), as a password network asks for its
        // password.
        if (net.known || ["open", "wep"].includes(net.security)) Status.connect(net.ssid);
        else {
            Ui.wifiEnterprise = net.security === "enterprise";
            Ui.wifiTarget = net.ssid;
            Ui.open("wifi", Ui.page === "quick" ? "quick" : "");
        }
    }
    onRemoved: if (net.known) Status.forget(net.ssid)
}
