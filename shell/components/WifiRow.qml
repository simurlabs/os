import QtQuick
import qs.services

// One Wi-Fi network. Enter connects: saved and open networks at once,
// others ask for the password on the Wi-Fi page. On the network in use,
// Enter does nothing; Delete forgets a saved one.
ListRow {
    id: row
    required property var modelData
    readonly property var net: modelData
    // Its place in the list: 1 to 9 connect from anywhere on the page.
    property int number: 0
    mark: number > 0 && number < 10 ? String(number) : ""

    title: net.ssid
    current: net.active
    busy: Status.wifiBusy === net.ssid
    detail: net.active ? "Connected" : (net.known ? "Saved" : Format.security(net))
    trailingIcon: net.active ? "check" : (net.security === "open" ? "" : "lock")
    leading: Component {
        SignalBars {
            signal: row.net.signal
            color: row.net.active ? Theme.accent : Theme.text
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
            Ui.open("wifi");
        }
    }
    onRemoved: if (net.known) Status.forget(net.ssid)
}
