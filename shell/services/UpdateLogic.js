.pragma library

// What the Updates panel says about an update (ADR 0338): its size, the
// step it is on, how far that step is, and why a restart is needed. Pure
// functions, so shell_logic_test.sh checks every word.

const PREFIX = "simurvan-progress ";
const STEPS = ["sync", "download", "snapshot", "install", "check"];

// One line the update printed, as its progress, or null when it is not a
// progress line (pacman's own output) or cannot be read.
function progressOf(line) {
    const l = String(line || "");
    if (l.indexOf(PREFIX) !== 0)
        return null;
    try {
        const p = JSON.parse(l.slice(PREFIX.length));
        return p && typeof p.step === "string" ? p : null;
    } catch (e) {
        return null;
    }
}

// Bytes as people read them: 740 KB, 8.4 MB, 184 MB, 1.2 GB; "" for none.
function bytes(n) {
    const b = Number(n) || 0;
    if (b <= 0)
        return "";
    const kb = b / 1024, mb = kb / 1024, gb = mb / 1024;
    if (gb >= 1)
        return (gb < 10 ? gb.toFixed(1) : Math.round(gb)) + " GB";
    if (mb >= 1)
        return (mb < 10 ? mb.toFixed(1) : Math.round(mb)) + " MB";
    return Math.max(1, Math.round(kb)) + " KB";
}

// How far a step is, 0 to 1; a step with no count is shown as moving.
function fraction(done, total) {
    const d = Number(done) || 0, t = Number(total) || 0;
    return t > 0 ? Math.max(0, Math.min(1, d / t)) : 0;
}

// The step's name, as the panel's big line says it.
function stepTitle(step) {
    switch (step) {
    case "sync":
        return "Checking the package lists";
    case "download":
        return "Downloading";
    case "snapshot":
        return "Taking a snapshot";
    case "install":
        return "Installing";
    case "check":
        return "Checking the new system";
    default:
        return "Starting";
    }
}

// How far, in the step's own unit: "84 MB of 184 MB", "7 of 12"; "" when
// the step has no count.
function stepCount(step, done, total) {
    if (step === "download" && total > 0)
        return bytes(done) === "" ? "0 of " + bytes(total) : bytes(done) + " of " + bytes(total);
    if (step === "install" && total > 0)
        return Math.min(done, total) + " of " + total;
    return "";
}

// Where the step is among the update's steps, from 0; -1 for none.
function stepIndex(step) {
    return STEPS.indexOf(step);
}

// Why a restart is needed, in a sentence; "" for none.
function rebootLine(why) {
    switch (why) {
    case "kernel":
        return "The new kernel starts after a restart.";
    case "microcode":
        return "The processor's new microcode loads at the next start.";
    case "graphics":
        return "The new graphics driver starts after a restart.";
    case "desktop":
        return "The new desktop starts after a restart.";
    default:
        return "";
    }
}

// What a package does in this update: "new", "leaves", or its versions.
function change(p) {
    if (!p)
        return "";
    if (p.added)
        return "new";
    if (p.dropped)
        return "leaves";
    if (p.from && p.to)
        return shortVersion(p.from) + " → " + shortVersion(p.to);
    return "";
}

// A version without the package release or the epoch, which say little
// to a person: "1:6.18.2.arch1-1" → "6.18.2".
function shortVersion(v) {
    let s = String(v || "");
    const colon = s.indexOf(":");
    if (colon >= 0)
        s = s.slice(colon + 1);
    const dash = s.lastIndexOf("-");
    if (dash > 0)
        s = s.slice(0, dash);
    return s.replace(/\.arch\d+$/, "");
}

// The summary under the headline before an update: the download and what
// comes along. "184 MB to download · 3 new packages come along".
function planLine(download, alsoCount) {
    const parts = [];
    const d = bytes(download);
    if (d !== "")
        parts.push(d + " to download");
    if (alsoCount === 1)
        parts.push("1 new package comes along");
    else if (alsoCount > 1)
        parts.push(alsoCount + " new packages come along");
    return parts.join(" · ");
}

// One package while the update runs (ADR 0338): waiting, downloading
// (with how far), downloaded, or installed; and what its row says.
function rowState(size, got, installed) {
    const s = Number(size) || 0, g = Number(got) || 0;
    if (installed)
        return { state: "installed", fraction: 1, text: "" };
    if (s > 0 && g >= s)
        return { state: "downloaded", fraction: 1, text: "Downloaded" };
    if (g > 0)
        return { state: "downloading", fraction: fraction(g, s), text: s > 0 ? bytes(g) + " of " + bytes(s) : bytes(g) };
    return { state: "waiting", fraction: 0, text: bytes(s) };
}

// The packages while the update runs, top to bottom in the order they
// download (`queue`), then those that leave (no download); before the
// download is known, the list as checked.
function runList(queue, packages) {
    const q = queue || [], p = packages || [];
    if (q.length === 0)
        return p.slice();
    const byName = {};
    for (const x of p)
        byName[x.name] = x;
    const rows = q.map(x => Object.assign({}, byName[x.name] || { name: x.name, along: true }, { size: x.size }));
    return rows.concat(p.filter(x => x.dropped));
}
