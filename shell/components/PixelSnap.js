.pragma library

// How far to move a thin upright stroke at `at` (logical pixels from its
// window's left edge) so it falls on a screen pixel's middle, at `ratio`
// screen pixels to a logical one (1.25 at 125%): never more than half a
// screen pixel either way (ADR 0347). At 100% it is half a logical pixel.
function shift(at, ratio) {
    const r = ratio > 0 ? ratio : 1;
    return (Math.floor(at * r) + 0.5) / r - at;
}
