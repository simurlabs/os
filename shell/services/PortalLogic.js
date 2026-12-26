.pragma library

// Sign-in pages and the Wi-Fi band (ADR 0331): every decision, as plain
// functions of plain values, run under node by tests/shell_portal_test.sh.
// Portal.qml is the one place that holds the state; it feeds events to
// step() and runs the effects it returns. Nothing here touches the shell.
//
// The model:
//   checking      NetworkManager's connectivity check is on
//   connectivity  "unknown", "none", "portal", "limited" or "full"
//   ssid          the Wi-Fi network in use, "" when none
//   uuid          its connection, from the probe ("" until then)
//   checkUri      NetworkManager's check address, from the probe
//   landed        where a plain request to it lands: the page's address
//   noticed       the connection already told about on this join
//   probing       a probe (`simurvan net portal`) is running
//   wantOpen      Sign in was asked before the address was known
//   sheet         the sign-in sheet's process is running
//   signedIn      the internet answered after a sign-in was asked; said
//                 once where the eye is, then "seen"
//
// Events: network {ssid}, connectivity {value}, probed {ssid, probe},
// open, exited {code}, check {on} (the person's switch), checkSaid {on}
// (NetworkManager's own word for it), seen.
//
// Effects: probe, notify {ssid}, launch {url, ssid}, close, recheck,
// failed, setCheck {on}.

// NetworkManager's NMConnectivityState, as Quickshell numbers it.
var WORDS = ["unknown", "none", "portal", "limited", "full"];

function word(n) {
    return typeof n === "number" && n >= 0 && n < WORDS.length ? WORDS[n] : "unknown";
}

function initial(checking) {
    return {
        checking: !!checking,
        connectivity: "unknown",
        ssid: "",
        uuid: "",
        checkUri: "",
        landed: "",
        noticed: "",
        probing: false,
        wantOpen: false,
        sheet: false,
        signedIn: false
    };
}

function needsSignIn(m) {
    return m.checking && m.connectivity === "portal" && m.ssid !== "";
}

function copy(m) {
    var o = {};
    for (var k in m)
        o[k] = m[k];
    return o;
}

// The sheet goes, if it is there.
function closeSheet(m, effects) {
    m.wantOpen = false;
    if (m.sheet) {
        m.sheet = false;
        effects.push({ kind: "close" });
    }
}

// Asked once while a sign-in is wanted and nothing is asking yet.
function maybeProbe(m, effects) {
    if (needsSignIn(m) && !m.probing) {
        m.probing = true;
        effects.push({ kind: "probe" });
    }
}

function launch(m, effects) {
    m.wantOpen = false;
    m.sheet = true;
    effects.push({ kind: "launch", url: m.checkUri, ssid: m.ssid });
}

function onNetwork(m, ev, effects) {
    var ssid = ev.ssid || "";
    if (ssid === m.ssid)
        return;
    // A new join: what was known of the last one goes with it.
    m.ssid = ssid;
    m.uuid = "";
    m.checkUri = "";
    m.landed = "";
    m.noticed = "";
    m.signedIn = false;
    closeSheet(m, effects);
    maybeProbe(m, effects);
}

function onConnectivity(m, ev, effects) {
    var before = m.connectivity;
    m.connectivity = ev.value;
    if (ev.value === "portal") {
        m.signedIn = false;
        maybeProbe(m, effects);
    } else if (ev.value === "full") {
        if (m.checking && m.ssid !== "" && (before === "portal" || m.sheet))
            m.signedIn = true;
        closeSheet(m, effects);
    } else if (ev.value === "none") {
        closeSheet(m, effects);
    }
}

function onProbed(m, ev, effects) {
    m.probing = false;
    // An answer for a network no longer in use says nothing of this one.
    if ((ev.ssid || "") !== m.ssid) {
        maybeProbe(m, effects);
        return;
    }
    var p = ev.probe;
    if (!p) {
        // Nothing to open: a Sign in that was waiting for the address
        // is told so, never left hanging.
        if (m.wantOpen) {
            m.wantOpen = false;
            effects.push({ kind: "failed" });
        }
        return;
    }
    m.uuid = p.uuid || "";
    m.checkUri = p.check_uri;
    m.landed = p.landed || p.check_uri;
    if (!needsSignIn(m))
        return;
    // Once per join, keyed by the connection.
    if (m.uuid !== "" && m.noticed !== m.uuid) {
        m.noticed = m.uuid;
        effects.push({ kind: "notify", ssid: m.ssid });
    }
    if (m.wantOpen && !m.sheet)
        launch(m, effects);
}

function onOpen(m, effects) {
    if (!needsSignIn(m) || m.sheet)
        return;
    if (m.checkUri !== "") {
        launch(m, effects);
        return;
    }
    m.wantOpen = true;
    maybeProbe(m, effects);
}

function onExited(m, ev, effects) {
    // Closed by the shell (online, the network gone): already handled.
    if (!m.sheet)
        return;
    m.sheet = false;
    if (ev.code === 0)
        effects.push({ kind: "recheck" });
    else if (ev.code !== 1)
        effects.push({ kind: "failed" });
}

function onCheck(m, on, effects) {
    m.checking = on;
    if (!on) {
        m.signedIn = false;
        closeSheet(m, effects);
    } else {
        maybeProbe(m, effects);
    }
}

// One event: the next model and what to do. The model given is never
// changed.
function step(model, ev) {
    var m = copy(model);
    var effects = [];
    switch (ev.type) {
    case "network":
        onNetwork(m, ev, effects);
        break;
    case "connectivity":
        onConnectivity(m, ev, effects);
        break;
    case "probed":
        onProbed(m, ev, effects);
        break;
    case "open":
        onOpen(m, effects);
        break;
    case "exited":
        onExited(m, ev, effects);
        break;
    case "check":
        if (!!ev.on !== m.checking)
            effects.push({ kind: "setCheck", on: !!ev.on });
        onCheck(m, !!ev.on, effects);
        break;
    case "checkSaid":
        if (!!ev.on !== m.checking)
            onCheck(m, !!ev.on, effects);
        break;
    case "seen":
        m.signedIn = false;
        break;
    }
    return { model: m, effects: effects };
}

// The page's address as people read it: no scheme, query or fragment, no
// trailing slash.
function place(url) {
    if (!url)
        return "";
    return String(url).replace(/^[a-z]+:\/\//i, "").replace(/[?#].*$/, "").replace(/\/+$/, "");
}

function secure(url) {
    return !!url && String(url).indexOf("https://") === 0;
}

// `simurvan net portal`'s answer, or null.
function parseProbe(text) {
    var p;
    try {
        p = JSON.parse(text);
    } catch (e) {
        return null;
    }
    if (!p || typeof p.check_uri !== "string" || p.check_uri === "")
        return null;
    return p;
}

// The bar's own steps (Status.wifiLevel).
function strength(signal) {
    return signal >= 67 ? "strong" : signal >= 34 ? "fair" : "weak";
}

// "5 GHz · channel 36 · strong": the band in use, read quietly.
function bandReading(band, channel, signal) {
    if (!band)
        return "";
    var parts = [band];
    if (channel > 0)
        parts.push("channel " + channel);
    parts.push(strength(signal));
    return parts.join(" · ");
}

// NetworkManager can keep a network on these (802-11-wireless.band a, bg);
// 6 GHz it cannot, so it is never a choice, only a reading.
var PINNABLE = ["2.4", "5"];

function pinOf(pin) {
    return PINNABLE.indexOf(pin) >= 0 ? pin : "auto";
}

// The Segmented's options: Auto and each band both the card and the
// network have; none when that leaves one band or less. A band the network
// is kept on stays a choice even out of reach, so it can be undone.
function bandOptions(card, network, pin) {
    card = card || [];
    network = network || [];
    var p = pinOf(pin);
    var bands = PINNABLE.filter(function (b) {
        return (card.indexOf(b) >= 0 && network.indexOf(b) >= 0) || b === p;
    });
    if (bands.length < 2 && p === "auto")
        return [];
    return [{ id: "auto", label: "Auto" }].concat(bands.map(function (b) {
        return { id: b, label: b + " GHz" };
    }));
}

function bandNote(pin) {
    var p = pinOf(pin);
    return p === "auto" ? "Joins the best band as you move." : "Stays on " + p + " GHz, even where another band is stronger.";
}

// The argument to `simurvan net band`, "" for anything that is not a pin.
function bandArg(id) {
    return id === "auto" || PINNABLE.indexOf(id) >= 0 ? id : "";
}
