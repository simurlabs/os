.pragma library
.import "MenuText.js" as MenuText

// The row of cards the Themes room and the wallpaper room show (ADR
// 0404), as plain functions, so the shell and tests/shell_themes_test.sh
// run the same code: which cards the letters typed keep and in what
// order, how far each card is from the chosen one round the endless row,
// and where each sits.

// The cards `typed` keeps, as indexes into `items`, best first; every card
// in its own order when nothing is typed. `words(item)` gives the names a
// card is found by (its name on screen, its folder's name), folded as the
// menu folds a search (case, accents: "rose" finds Rosé Pine). A card
// whose name holds the letters together is kept; only when no card does
// are the cards that hold them in order kept ("tkn" finds Tokyo Night),
// so a few letters never bring in a row of near misses.
function filtered(items, typed, words) {
    const q = MenuText.fold(String(typed || "").trim());
    const all = [];
    for (let i = 0; i < items.length; i++)
        all.push(i);
    if (q === "")
        return all;
    const together = [], inOrder = [];
    for (let i = 0; i < items.length; i++) {
        let best = 0, whole = false;
        const ws = words(items[i]) || [];
        for (let k = 0; k < ws.length; k++) {
            const w = MenuText.fold(ws[k]);
            if (w === "")
                continue;
            const s = MenuText.score(q, w);
            if (s > best)
                best = s;
            if (w.indexOf(q) >= 0)
                whole = true;
        }
        if (best <= 0)
            continue;
        (whole ? together : inOrder).push({ i: i, s: best });
    }
    const kept = together.length > 0 ? together : inOrder;
    // Best first; equal ones in the cards' own order (a stable sort).
    kept.sort((a, b) => b.s - a.s || a.i - b.i);
    return kept.map(k => k.i);
}

// Where each card is in `order`: its position, or -1 when it is not kept.
function positions(n, order) {
    const out = [];
    for (let i = 0; i < n; i++)
        out.push(-1);
    for (let p = 0; p < order.length; p++)
        out[order[p]] = p;
    return out;
}

// How far position `pos` is from the chosen position `at` round an
// endless row of `n`: 0 the chosen one, negative before it, positive after
// it; as many on each side as fit (the one left over in an even row goes
// after).
function distance(pos, at, n) {
    if (n <= 0 || pos < 0)
        return 0;
    let d = ((pos - at) % n + n) % n;
    if (d > n / 2)
        d -= n;
    return d;
}

// The step from position `from` to `to` round the row, the short way.
function step(from, to, n) {
    return distance(to, from, n);
}

// Whether a card that moved from distance `was` to `now` slides there:
// it did when the row turned by `turned` and the card went with it; one
// that came round from the far end, or any card when the row did not turn
// (the letters typed changed), is put in its place at once.
function slides(was, now, turned) {
    return turned !== 0 && now - was === -turned;
}

// The size each card is drawn at, by its distance from the chosen one:
// the chosen card whole, the others much smaller (Saman, 2027-01-01).
const scales = [1, 0.56, 0.44, 0.36];
// The farthest a card is drawn: past it a card is not on the screen.
const farthest = scales.length - 1;
function scaleAt(d) {
    const a = Math.abs(d);
    return a <= farthest ? scales[a] : scales[farthest];
}
// How bright each card is: the chosen one whole, the others dimmer.
const shades = [1, 0.72, 0.52, 0.38];
function shadeAt(d) {
    const a = Math.abs(d);
    return a <= farthest ? shades[a] : 0;
}

// Where the centre of the card at distance `d` is, from the centre of the
// chosen card `w` wide, with `gap` between cards as drawn (each card
// scaled): so the gaps stay equal however small the cards get.
function offset(d, w, gap) {
    const a = Math.abs(d);
    let x = 0;
    for (let k = 1; k <= a; k++)
        x += w * scaleAt(k - 1) / 2 + gap + w * scaleAt(k) / 2;
    return d < 0 ? -x : x;
}

// Whether the card at distance `d` is, at rest, on a screen `sw` wide
// (some of it inside the screen): what a closed room keeps a copy of
// (ADR 0412).
function onScreen(d, w, gap, sw) {
    return Math.abs(offset(d, w, gap)) - w * scaleAt(d) / 2 < sw / 2;
}

// The chosen card's size on a screen `sw` by `sh`: about half the screen,
// 880 by 550 on 1920 by 1080, 16:10, never taller than half the screen.
function cardSize(sw, sh) {
    const w = Math.round(Math.min(sw * 880 / 1920, sh * 550 / 1080 * 1.6));
    return { w: w, h: Math.round(w / 1.6) };
}

// Whether the pointer really moved, from `was` (where it was last seen,
// or null since the row came on the screen) to `now`, by a pixel or more
// (ADR 0419). A card sliding under a still pointer, or the room opening
// under it, is no move: the pointer is where it was, only the cards moved.
function moved(was, now) {
    return was !== null && (Math.abs(now.x - was.x) >= 1 || Math.abs(now.y - was.y) >= 1);
}
