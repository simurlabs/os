.pragma library

// The Themes room's cache of rendered themes (ADR 0251, 0398), as plain
// functions, so the shell and tests/shell_themes_test.sh run the same
// code. Each card `simurvan theme list --json --watch` writes carries a
// `stamp`, a hash of what its theme is made from (its files, its folders,
// `theme.strict`); a render is kept with the stamp it was rendered from,
// and is good only while the list still gives its theme that stamp
// (Greptile on #484 and #486).

// The stamp the list gives the theme `name`, or undefined when it is not
// in the list.
function stampOf(list, name) {
    for (const t of list)
        if (t.name === name)
            return t.stamp;
    return undefined;
}

// The renders still good for `list`: one whose theme is gone, or whose
// theme is now made from something else than it was rendered from, is
// dropped (rendered again when tried next). `dropped` says whether any was.
function kept(worn, list) {
    const out = {};
    let dropped = false;
    for (const n of Object.keys(worn)) {
        const s = stampOf(list, n);
        if (s !== undefined && worn[n].stamp === s)
            out[n] = worn[n];
        else
            dropped = true;
    }
    return {
        worn: out,
        dropped: dropped
    };
}

// Whether a render of `name` started from `stamp` is still of the theme
// as the list gives it now: a theme changed while it was being rendered
// gives a render of its old colours, never kept.
function current(list, name, stamp) {
    return stamp !== undefined && stampOf(list, name) === stamp;
}

// Whether the theme being tried, `wanted`, is gone from `list` (its folder
// removed or renamed while it was shown): the trying then ends and the
// theme in use is put back, so Enter never keeps another card's theme
// while the gone one is still on the desktop (Greptile on #484).
function lost(list, wanted) {
    return wanted !== "" && stampOf(list, wanted) === undefined;
}

// Whether `wanted` is rendered again once a render of `rendered` ended
// (`stale`: of colours its theme no longer has): it is wanted, has no
// render kept and is still in the list, and it was not the one just
// rendered, unless that render was stale. A theme gone from the list is
// never rendered again, so its render never starts over and over
// (Greptile on #484).
function again(list, wanted, worn, rendered, stale) {
    return wanted !== "" && !worn[wanted] && stampOf(list, wanted) !== undefined
        && (wanted !== rendered || stale);
}
