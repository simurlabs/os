pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import Quickshell.Services.UPower
import "WifiArgs.js" as WifiArgs

// Machine status, plus the actions the panels run.
//
// Reading: Wi-Fi and the power profile come live from D-Bus through
// Quickshell (Quickshell.Networking, PowerProfiles), so they change the
// moment the machine does and cost nothing while idle; the profile once
// power-profiles-daemon has answered the status process (below). Battery,
// brightness and night light come from `simurvan status --watch` (Rust),
// which only reads files on its fast tick; its Wi-Fi and profile values are
// a fallback for when the D-Bus services are missing or not up yet.
//
// Acting: every action goes through `simurvan`, never through a shell
// string, so names and passwords cannot be misread as commands.
Singleton {
    id: root

    // { enabled, ssid, signal }: live from NetworkManager when there is a
    // Wi-Fi device, else what simurvan last reported.
    readonly property var wifi: liveWifi !== null ? liveWifi : rustWifi
    property var rustWifi: null
    property var battery: null       // { percent, state, minutes, low }
    property var brightness: null    // percent or null
    property var powerProfile: null  // "power-saver" | "balanced" | "performance" | null
    // Automatic power profiles (ADR 0261): { on, target } on a machine with
    // a battery, else null; target is the service's last choice.
    property var powerAuto: null
    property var dnd: null           // bool (simurvan dnd; ADR 0194), null before the first read
    property bool nightLight: false
    property bool online: false      // the status process is delivering

    // Wi-Fi networks for the panel, newest scan.
    property var networks: []
    property bool scanning: false
    property string wifiBusy: ""     // SSID being connected, or ""
    property string wifiError: ""

    readonly property int wifiLevel: {
        if (!wifi || !wifi.enabled || !wifi.ssid) return 0;
        const s = wifi.signal || 0;
        return s >= 67 ? 3 : s >= 34 ? 2 : 1;
    }

    // The Wi-Fi device NetworkManager manages, if any.
    readonly property var wifiDevice: {
        const devs = Networking.devices.values;
        for (let i = 0; i < devs.length; i++)
            if (devs[i].type === DeviceType.Wifi) return devs[i];
        return null;
    }
    readonly property var liveWifi: {
        const d = root.wifiDevice;
        if (d === null) return null;
        if (!Networking.wifiEnabled) return { enabled: false, ssid: null, signal: null };
        const nets = d.networks.values;
        for (let i = 0; i < nets.length; i++) {
            if (nets[i].connected)
                return { enabled: true, ssid: nets[i].name, signal: Math.round(nets[i].signalStrength * 100) };
        }
        return { enabled: true, ssid: null, signal: null };
    }

    // power-profiles-daemon tells us about every change, including ones made
    // outside the shell (powerprofilesctl, another app). Only once the daemon
    // answers, which the status process shows by reading a profile from it:
    // the first use of Quickshell's PowerProfiles asks the daemon for its
    // interface synchronously, on the thread that loads the whole shell, and
    // a daemon not up yet (its unit starts after multi-user.target) holds that
    // call for D-Bus's 25 s timeout, with no island and no rail on the screen
    // meanwhile (ADR 0036, amendment of 2026-12-04).
    property bool profileDaemon: false
    Connections {
        target: root.profileDaemon ? PowerProfiles : null
        function onProfileChanged() {
            switch (PowerProfiles.profile) {
            case PowerProfile.PowerSaver: root.powerProfile = "power-saver"; break;
            case PowerProfile.Balanced: root.powerProfile = "balanced"; break;
            case PowerProfile.Performance: root.powerProfile = "performance"; break;
            }
            root.profileLive = true;
        }
    }
    property bool profileLive: false
    // Performance only where the hardware has it; asked of the daemon only
    // once it answers (above).
    readonly property bool hasPerformance: !root.profileDaemon || PowerProfiles.hasPerformanceProfile

    function apply(line) {
        let s;
        try { s = JSON.parse(line); } catch (e) { return; }
        root.rustWifi = s.wifi;
        root.battery = s.battery;
        root.brightness = s.brightness;
        if (!root.profileLive) root.powerProfile = s.power_profile;
        if (s.power_profile) root.profileDaemon = true;
        root.powerAuto = s.power_auto ?? null;
        root.dnd = s.dnd;
        root.nightLight = s.night_light === true;
        // hyprsunset starts neutral at login: put night light back on.
        if (!root.online && !root.restored && root.nightLight) {
            root.restored = true;
            setNightLight(true);
        }
        root.online = true;
    }
    property bool restored: false

    // Run `simurvan <args>`; `done(ok, stderr)` is called when it exits.
    function run(args, done, stdinText) { start(["simurvan"].concat(args), done, stdinText); }
    // As root, through pkexec, which asks for the password.
    function runRoot(args, done) { start(["pkexec", "simurvan"].concat(args), done); }

    function start(command, done, stdinText) {
        const p = runner.createObject(root, {
            command: command,
            stdinEnabled: stdinText !== undefined,
            input: stdinText !== undefined ? stdinText : ""
        });
        p.finished.connect((ok, err) => {
            if (done) done(ok, err);
            refresh();
            p.destroy();
        });
        p.running = true;
    }

    function refresh() {
        if (!once.running) once.running = true;
    }

    // ADR 0294: a scan asked for while one runs is not lost: it runs right
    // after (a fresh look wins over a quick one).
    property bool scanAgain: false
    property bool scanAgainRescan: false
    function scan(rescan) {
        if (scanList.running) {
            root.scanAgain = true;
            root.scanAgainRescan = root.scanAgainRescan || !!rescan;
            return;
        }
        root.scanning = true;
        scanList.command = ["simurvan", "wifi", "list"].concat(rescan ? ["--rescan"] : []);
        scanList.running = true;
    }
    // ADR 0294: the networks are known before the panel opens: read once at
    // start (NetworkManager's last scan, no new one) and again whenever the
    // network in use changes, so the panel opens on the list as it is.
    readonly property string liveSsid: liveWifi !== null && liveWifi.ssid ? liveWifi.ssid : ""
    onLiveSsidChanged: scan(false)
    // The network in use: the live word, else the last list's (when
    // NetworkManager's networks are not read yet). Net reads its link and
    // delay for it.
    readonly property string wifiSsid: {
        if (liveSsid !== "") return liveSsid;
        if (liveWifi !== null && !liveWifi.enabled) return "";
        const a = networks.find(n => n.active);
        return a ? a.ssid : "";
    }
    Component.onCompleted: scan(false)

    // `enterprise`: { identity, eap, domain } for an 802.1X network.
    function connect(ssid, password, enterprise) {
        root.wifiBusy = ssid;
        root.wifiError = "";
        run(WifiArgs.connect(ssid, password !== undefined, enterprise), (ok, err) => {
            root.wifiBusy = "";
            root.wifiError = ok ? "" : (err || "Could not connect");
            scan(false);
        }, password);
    }

    function setWifi(on) { run(["wifi", on ? "on" : "off"], () => scan(false)); }
    function disconnect() { run(["wifi", "disconnect"], () => scan(false)); }
    function forget(ssid) { run(WifiArgs.forget(ssid), () => scan(false)); }
    function setBrightness(p) { root.brightness = p; run(["brightness", String(Math.round(p))]); }
    function setProfile(p) { root.powerProfile = p; run(["power-profile", p]); }
    // The machine's setting, root's (ADR 0261); `done(ok)` when it is said.
    function setPowerAuto(on, done) { runRoot(["power-auto", on ? "on" : "off"], done); }
    function setDnd(on) { root.dnd = on; run(["dnd", on ? "on" : "off"]); }
    function setNightLight(on) { root.nightLight = on; run(["night-light", on ? "on" : "off"]); }

    Component {
        id: runner
        Process {
            id: proc
            signal finished(bool ok, string err)
            property string input: ""
            stderr: StdioCollector { id: errOut }
            // The password goes over stdin, then stdin is closed so
            // simurvan sees the end of it. It is never kept afterwards.
            onStarted: {
                if (stdinEnabled) {
                    write(input);
                    input = "";
                    stdinEnabled = false;
                }
            }
            onExited: (code, status) => proc.finished(code === 0, errOut.text.trim().replace(/^error: /, ""))
        }
    }

    Process {
        id: watch
        command: ["simurvan", "status", "--watch"]
        running: true
        stdout: SplitParser { onRead: line => root.apply(line) }
        onExited: {
            root.online = false;
            restart.start();
        }
    }

    // If the status process dies, start it again, but not in a tight loop.
    Timer {
        id: restart
        interval: 3000
        onTriggered: watch.running = true
    }

    // On the charger (ADR 0270): UPower's own power-source reading when
    // its daemon answers, else the battery's state. A laptop drawing more
    // than its charger gives reads "discharging" while plugged in.
    readonly property bool plugged: {
        const d = UPower.displayDevice;
        if (d !== null && d.ready && d.isPresent)
            return !UPower.onBattery;
        return battery !== null && battery.state !== "discharging" && battery.state !== "unknown";
    }

    // The charger plugged in or out shows at once (ADR 0270), not at the
    // next 2 s read: UPower says so on D-Bus, and one status read follows.
    Connections {
        target: UPower
        function onOnBatteryChanged() {
            once.running = true;
        }
    }

    Process {
        id: once
        command: ["simurvan", "status"]
        stdout: SplitParser { onRead: line => root.apply(line) }
    }

    Process {
        id: scanList
        stdout: StdioCollector {
            onStreamFinished: {
                // ADR 0294: a failed read keeps the last list, not an empty one.
                try { root.networks = JSON.parse(text); } catch (e) {}
            }
        }
        onExited: {
            root.scanning = false;
            if (root.scanAgain) {
                const again = root.scanAgainRescan;
                root.scanAgain = false;
                root.scanAgainRescan = false;
                root.scan(again);
            }
        }
    }
}
