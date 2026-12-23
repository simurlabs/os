.pragma library

// The Wi-Fi page's rows (ADR 0204, 0211), as a plain function so
// tests/shell_logic_test.sh runs it without Quickshell.
//
// The network in use is a row too, the first under Saved: its 1 focuses
// it and Delete twice forgets it, like any saved network. Left out of the
// rows, the network a person is on could not be forgotten from the panel
// at all (the installed-system panel test, ADR 0228).

// In the Saved group: saved, or the one in use.
function saved(n) {
    return !!n && (!!n.known || !!n.active);
}

// `networks` as `simurvan wifi list` gives them (by strength): the one in
// use first, then the other saved ones, then the rest; each group keeps
// its order.
function rows(networks) {
    const all = networks || [];
    return all.filter(n => n.active)
        .concat(all.filter(n => !n.active && saved(n)), all.filter(n => !saved(n)));
}

// The fan's level from a signal in percent, as the bar's icon draws it
// (Status.wifiLevel): 1 weak, 2 fair, 3 strong.
function levelOf(signal) {
    const s = signal || 0;
    return s >= 67 ? 3 : s >= 34 ? 2 : 1;
}

// ADR 0294: the networks as the page shows them, with NetworkManager's live
// word on which one is in use (`live`: Status.liveWifi, { enabled, ssid,
// signal }, or null without a Wi-Fi device). The list from `simurvan wifi
// list` can be seconds old, or not read yet when the panel opens; the live
// word is never late. So the network in use is marked from it (its signal
// too), and when the list does not have it yet it is added as a saved row
// at the top. Wi-Fi off, no row is in use. When the live word names no
// network (connected to none, or NetworkManager's networks not read yet,
// as just after login) the list stands as it is: a disconnect reaches the
// list within a moment anyway (Status scans when the network in use
// changes), and a live word not ready yet must never say "Not connected".
// Without a live word the list stands too.
function withLive(networks, live) {
    const all = (networks || []).slice();
    if (!live)
        return all;
    if (!live.enabled)
        return all.map(n => n.active ? Object.assign({}, n, { active: false }) : n);
    const ssid = live.ssid || "";
    if (ssid === "")
        return all;
    let found = false;
    const out = all.map(n => {
        const on = n.ssid === ssid && !found;
        if (on)
            found = true;
        if (on === !!n.active && !(on && typeof live.signal === "number"))
            return n;
        return Object.assign({}, n, { active: on }, on && typeof live.signal === "number" ? { signal: live.signal } : {});
    });
    if (!found)
        out.unshift({ ssid: ssid, signal: typeof live.signal === "number" ? live.signal : 0, security: "", active: true, known: true });
    return out;
}
