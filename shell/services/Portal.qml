pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import "PortalLogic.js" as Logic

// Sign-in pages (ADR 0331): the hotel's, the airport's, the café's. The
// one place the shell keeps what it knows of them; the panel, its row,
// its card and the switch only bind to the properties below and call
// open(), setChecking() and seen().
//
// NetworkManager already asks one fixed address every few minutes whether
// the internet answers (its connectivity check); when someone else
// answers it says "portal". This service feeds that word, the network in
// use and NetworkManager's switch to PortalLogic.js as events, keeps the
// model it returns, and runs the effects it asks for:
//   probe     `simurvan net portal`: the check address, where it lands,
//             the connection in use
//   notify    one shell notice per join: "<network> needs you to sign
//             in", with Sign in
//   launch    the sign-in sheet: a separate small process (qml6 with
//             signin/SignIn.qml), a private web view that keeps nothing;
//             the check address, the network and the look in, its exit
//             code out (0 Done, 1 Cancel or Esc, 3 no web engine)
//   close     the sheet ended by the shell (SIGTERM): online, or the
//             network gone
//   recheck   NetworkManager asked again now (after Done)
//   failed    a notice that the page did not open
//   setCheck  NetworkManager's own switch, which it keeps
Singleton {
    id: root

    property var model: Logic.initial(Networking.connectivityCheckEnabled)

    readonly property string connectivity: model.connectivity
    readonly property bool checking: model.checking
    readonly property bool needsSignIn: Logic.needsSignIn(model)
    readonly property string ssid: model.ssid
    // The sign-in page's own address as people read it, and whether it is
    // encrypted.
    readonly property string place: Logic.place(model.landed)
    readonly property bool secure: Logic.secure(model.landed)
    readonly property bool sheetOpen: model.sheet
    // The internet answered after a sign-in was asked: said once.
    readonly property bool signedIn: model.signedIn

    function open() {
        send({
            type: "open"
        });
    }
    function setChecking(on) {
        send({
            type: "check",
            on: on
        });
    }
    function seen() {
        send({
            type: "seen"
        });
    }

    function send(ev) {
        const r = Logic.step(root.model, ev);
        root.model = r.model;
        run(r.effects);
    }

    function run(effects) {
        for (const e of effects) {
            if (e.kind === "probe")
                probe();
            else if (e.kind === "notify")
                notify(["--action=signin=Sign in", e.ssid + " needs you to sign in", "Sign in to use the internet."]);
            else if (e.kind === "launch")
                launch(e);
            else if (e.kind === "close")
                sheetProc.signal(15);
            else if (e.kind === "recheck")
                Networking.checkConnectivity();
            else if (e.kind === "failed")
                notify(["The sign-in page did not open", "Open any web address in your browser to reach it."]);
            else if (e.kind === "setCheck")
                Networking.connectivityCheckEnabled = e.on;
        }
    }

    // The look the sheet wears: the theme's colours and sizes, as JSON.
    function look() {
        return JSON.stringify({
            dark: Theme.dark,
            surface: String(Theme.surface),
            raised: String(Theme.raised),
            text: String(Theme.text),
            subtext: String(Theme.subtext),
            muted: String(Theme.muted),
            accent: String(Theme.accent),
            accentInk: String(Theme.accentInk),
            border: String(Theme.border),
            font: Theme.font,
            textScale: Appearance.textScale,
            radius: Theme.radiusInner,
            radiusSmall: Theme.radiusSmall,
            reducedMotion: Theme.reducedMotion
        });
    }
    function launch(e) {
        // One surface at a time: the panel (a layer above windows that
        // holds the keyboard) goes before the sheet's window comes.
        Ui.close();
        sheetProc.command = ["qml6", Quickshell.shellPath("signin/SignIn.qml"), "--", e.url, e.ssid, root.look()];
        sheetProc.running = true;
    }

    // The probe: one at a time; asked again once a running one ends.
    property string probeFor: ""
    property bool probeAgain: false
    function probe() {
        if (probeProc.running) {
            root.probeAgain = true;
            return;
        }
        root.probeFor = root.model.ssid;
        probeProc.running = true;
    }

    // A notice; a newer one replaces one still waiting for its button.
    property var pendingNotice: null
    function notify(args) {
        const cmd = ["notify-send", "--app-name=Wi-Fi", "--icon=network-wireless", "--wait"].concat(args);
        if (noticeProc.running) {
            root.pendingNotice = cmd;
            noticeProc.signal(15);
            return;
        }
        noticeProc.command = cmd;
        noticeProc.running = true;
    }

    Process {
        id: probeProc
        command: ["simurvan", "net", "portal"]
        stdout: StdioCollector {
            onStreamFinished: root.send({
                type: "probed",
                ssid: root.probeFor,
                probe: Logic.parseProbe(text)
            })
        }
        onExited: if (root.probeAgain) {
            root.probeAgain = false;
            root.probe();
        }
    }
    Process {
        id: sheetProc
        onExited: code => root.send({
                type: "exited",
                code: code
            })
    }
    Process {
        id: noticeProc
        stdout: SplitParser {
            onRead: line => {
                if (line.trim() === "signin")
                    root.open();
            }
        }
        onExited: if (root.pendingNotice !== null) {
            noticeProc.command = root.pendingNotice;
            root.pendingNotice = null;
            noticeProc.running = true;
        }
    }

    // What NetworkManager and the network in use say, as events.
    readonly property string liveWord: Logic.word(Networking.connectivity)
    readonly property string liveSsid: Status.wifiSsid
    onLiveWordChanged: send({
        type: "connectivity",
        value: root.liveWord
    })
    onLiveSsidChanged: send({
        type: "network",
        ssid: root.liveSsid
    })
    Connections {
        target: Networking
        function onConnectivityCheckEnabledChanged() {
            root.send({
                type: "checkSaid",
                on: Networking.connectivityCheckEnabled
            });
        }
    }
    Component.onCompleted: {
        send({
            type: "network",
            ssid: root.liveSsid
        });
        send({
            type: "connectivity",
            value: root.liveWord
        });
    }
}
