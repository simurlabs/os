.pragma library

// The bar glyph's extra on Scroll and Stack (ADR 0370), as plain functions
// tests/shell_logic_test.sh runs with node. A window is Hyprland's client
// as Quickshell's toplevel last read it: { address, at: [x, y], workspace,
// floating }; one not described yet (no `at`) is left out.

function tiledOn(wins, ws) {
    const out = [];
    for (const w of wins || []) {
        if (!w || !w.at || w.floating || String(w.workspace) !== String(ws))
            continue;
        out.push(w);
    }
    return out;
}

// Scroll: the workspace's columns (tiled windows by their left edge, a
// column counted once) and which one holds the focus (-1: none there).
function tape(wins, ws, focused) {
    const tiled = tiledOn(wins, ws);
    const xs = [];
    for (const w of tiled) {
        if (xs.indexOf(w.at[0]) < 0)
            xs.push(w.at[0]);
    }
    xs.sort((a, b) => a - b);
    const f = tiled.find(w => w.address === focused);
    return { index: f ? xs.indexOf(f.at[0]) : -1, count: xs.length };
}

// The dots: none for one column, one each up to five, then five with the
// lit one placed along them, so the ends light at the ends.
function dots(t) {
    if (!t || t.count < 2)
        return [];
    const n = Math.min(t.count, 5);
    const lit = t.index < 0 ? -1 : (t.count <= 5 ? t.index : Math.round(t.index * (n - 1) / (t.count - 1)));
    const out = [];
    for (let i = 0; i < n; i++)
        out.push(i === lit);
    return out;
}

// Stack: which window of how many, "2 / 4", in the order Hyprland lists
// them; nothing for one window or when the focus is elsewhere.
function stackText(wins, ws, focused) {
    const tiled = tiledOn(wins, ws);
    const i = tiled.findIndex(w => w.address === focused);
    return tiled.length < 2 || i < 0 ? "" : (i + 1) + " / " + tiled.length;
}
