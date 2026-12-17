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
