.pragma library

// The `simurvan wifi` arguments for joining and forgetting a network
// (Status.qml). Plain functions, so tests/shell_logic_test.sh runs them
// without Quickshell.
//
// The network's name always comes last, after "--". A name is whatever an
// access point nearby broadcasts, and simurvan's argument parser reads
// anything before "--" that starts with "-" as an option: "-Guest" could
// not be joined or forgotten (an unknown option), and "--help" printed
// help and exited 0, so the panel showed success and nothing happened
// (audit SH-L5).

// Join `ssid`; with `withPassword`, simurvan reads the password from stdin.
// `enterprise` ({ identity, eap: "peap" | "ttls", domain }) joins an
// enterprise (802.1X) network (ADR 0187). Its values go as one argument
// each, `--identity=VALUE`, so a user name that starts with "-" is a value,
// never an option.
function connect(ssid, withPassword, enterprise) {
    const e = enterprise || null;
    const sign = e === null ? [] : ["--identity=" + e.identity, "--eap=" + (e.eap === "ttls" ? "ttls" : "peap")]
        .concat(e.domain ? ["--domain=" + e.domain] : []);
    return ["wifi", "connect"].concat(withPassword ? ["--password-stdin"] : [], sign, ["--", ssid]);
}

// Remove the saved network `ssid`.
function forget(ssid) {
    return ["wifi", "forget", "--", ssid];
}
