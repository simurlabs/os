.pragma library
// What the card for a locked drive says (ADR 0318). Pure: Drives.qml
// holds the questions, DriveAsk.qml draws the first.

// The drive by the name a person knows it by: its maker and model, else
// its label, else its device's last part (sdc1).
function title(a) {
    if (!a)
        return "";
    const n = String(a.name || "").trim();
    if (n !== "")
        return n;
    const l = String(a.label || "").trim();
    if (l !== "")
        return l;
    const d = String(a.device || "");
    return d.slice(d.lastIndexOf("/") + 1);
}

// A size as the box says it, in powers of 1000: 30 752 000 000 bytes is
// "31 GB", 2 000 398 934 016 is "2 TB", 1 500 000 000 000 is "1.5 TB".
// Unknown (0) says nothing.
function sizeText(bytes) {
    const b = Number(bytes);
    if (!Number.isFinite(b) || b <= 0)
        return "";
    const units = [["TB", 1e12], ["GB", 1e9], ["MB", 1e6]];
    for (const [u, f] of units) {
        if (b >= f) {
            const v = b / f;
            const r = v < 10 ? Math.round(v * 10) / 10 : Math.round(v);
            return String(r) + " " + u;
        }
    }
    return "1 MB";
}

// The name and the size, as one drive is told by them.
function said(a) {
    const s = sizeText(a ? a.size : 0);
    const t = title(a);
    return s === "" ? t : t + " · " + s;
}

// The card's first line: the name, then the size when known. When another
// drive waiting reads the same (two sticks of one model and size, or two
// locked parts of one drive), its label and device are added, so a
// passphrase is typed for the drive meant (review on #377).
function line(a, all) {
    const t = said(a);
    if (!a || !Array.isArray(all) || !all.some(x => x && x.id !== a.id && said(x) === t))
        return t;
    const l = String(a.label || "").trim();
    const d = String(a.device || "");
    const dev = d.slice(d.lastIndexOf("/") + 1);
    return [t, l, dev].filter(x => x !== "" && x !== title(a)).join(" · ");
}

// Which question a button's press answers (review on #377): the one shown
// when the pointer went down (`held`), only while it is still the one
// shown; a key's press (`held` < 0), the one shown now. -1: none.
function target(held, ask) {
    if (!ask)
        return -1;
    if (held < 0)
        return ask.id;
    return ask.id === held ? held : -1;
}

// The line under it: what this is, or that the last passphrase did not
// open it.
function note(a) {
    return a && a.again ? "That passphrase did not open it. Try again." : "It is encrypted. Its passphrase opens it until you take it out.";
}

// More than one drive waiting: the rest, in a few words, or nothing.
function more(n) {
    return n > 1 ? (n - 1 === 1 ? "1 more drive is waiting" : (n - 1) + " more drives are waiting") : "";
}

// Where the card sits (Greptile on #377): beside the bar on whichever edge
// it is, at that edge's middle, `gap` clear of its `thickness`. Only the
// bar's own edge is anchored, so the layer centres the card along it. An
// edge not known reads as the top, the bar's first place.
function place(edge, thickness, gap) {
    const e = ["top", "bottom", "left", "right"].indexOf(edge) >= 0 ? edge : "top";
    const m = thickness + gap;
    return {
        top: e === "top",
        bottom: e === "bottom",
        left: e === "left",
        right: e === "right",
        mTop: e === "top" ? m : 0,
        mBottom: e === "bottom" ? m : 0,
        mLeft: e === "left" ? m : 0,
        mRight: e === "right" ? m : 0
    };
}
