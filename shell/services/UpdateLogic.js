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
    // ADR 0369: the queue's versions are what the transaction brings, read
    // after the lists were synced: they win over the check's.
    const rows = q.map(x => Object.assign({}, byName[x.name] || { name: x.name, along: true }, { size: x.size }, x.to ? { from: x.from || "", to: x.to } : {}));
    return rows.concat(p.filter(x => x.dropped));
}

// ---- ADR 0369: the update window, larger and clearer.

// The window's size: 760 x 580, never past 92 % of the screen's width or
// 80 % of its height.
function windowSize(w, h) {
    return {
        width: Math.round(Math.min(760, (Number(w) || 800) * 0.92)),
        height: Math.round(Math.min(580, (Number(h) || 800) * 0.8))
    };
}

// Bytes for the window's numbers: a decimal below 100, "0 KB" for none.
// "90.4 MB", "141 MB", "1.2 GB".
function bytesFine(n) {
    const b = Math.max(0, Number(n) || 0);
    const kb = b / 1024, mb = kb / 1024, gb = mb / 1024;
    const one = x => (x < 100 ? (Math.round(x * 10) / 10).toFixed(1) : String(Math.round(x)));
    if (gb >= 1)
        return one(gb) + " GB";
    if (mb >= 1)
        return one(mb) + " MB";
    return Math.round(kb) + " KB";
}

// The download speed: "11.6 MB/s", "0 KB/s".
function speedText(bps) {
    return bytesFine(bps) + "/s";
}

// Under the size left: "Left of 386 MB"; "Left" before the total is known.
function leftOf(total) {
    return (Number(total) || 0) > 0 ? "Left of " + bytesFine(total) : "Left";
}

// Done of all: "2 of 14".
function countOf(done, total) {
    const t = Math.max(0, Number(total) || 0);
    return Math.min(Math.max(0, Number(done) || 0), t) + " of " + t;
}

// A version without its epoch: "1:2.4-1" → "2.4-1".
function withoutEpoch(v) {
    const s = String(v || "");
    const colon = s.indexOf(":");
    return colon >= 0 ? s.slice(colon + 1) : s;
}

// A package's version change for its row (Saman 2026-12-29): "6.18.2 →
// 6.18.3", short; the whole versions when only the release moved
// ("1.0-1 → 1.0-2"); the coming version alone for a package not there yet;
// "new" or "leaves" when no version is known.
function versions(p) {
    if (!p)
        return "";
    if (p.dropped)
        return "leaves";
    const from = String(p.from || ""), to = String(p.to || "");
    if (from !== "" && to !== "") {
        let a = shortVersion(from), b = shortVersion(to);
        if (a === b) {
            a = withoutEpoch(from);
            b = withoutEpoch(to);
        }
        // Only the epoch moved: the whole versions (Greptile on #428).
        if (a === b) {
            a = from;
            b = to;
        }
        return a + " → " + b;
    }
    if (to !== "")
        return shortVersion(to);
    return p.added ? "new" : "";
}

// How many packages are downloaded: those with every byte.
function downloadedCount(queue, got) {
    const g = got || {};
    return (queue || []).filter(x => (Number(x.size) || 0) > 0 && (Number(g[x.name]) || 0) >= x.size).length;
}

// The package moving most in one download line: the one whose bytes grew
// most since the last; "" when none moved.
function movingMost(before, files) {
    const b = before || {}, f = files || {};
    let best = "", most = 0;
    for (const n in f) {
        const gain = (Number(f[n]) || 0) - (Number(b[n]) || 0);
        if (gain > most) {
            most = gain;
            best = n;
        }
    }
    return best;
}

// Where pacman is in its transaction, in plain words.
function installTitle(phase) {
    if (phase === "verify")
        return "Checking packages";
    if (phase === "hooks")
        return "Finishing up";
    return "Installing";
}

// The update stopped because the connection went (ADR 0368's own words).
function isOffline(error) {
    return String(error || "").indexOf("Connection lost") === 0;
}

// The right of a row while the update downloads: its bytes of its size
// while it comes, its size alone otherwise.
function rowRight(state, got, size) {
    if (state === "downloading")
        return bytesFine(got) + " / " + bytesFine(size);
    return (Number(size) || 0) > 0 ? bytesFine(size) : "";
}

// The right of a row while the update installs; a package the pass does
// not install (held back, CodeRabbit on #428) is said so.
// A package the update removes is never among the download's targets: it
// waits, then reads Removed (Greptile on #428). `row` is a row or a name.
function installRow(row, installed, current, targets) {
    const name = typeof row === "string" ? row : row.name;
    const dropped = typeof row !== "string" && row.dropped === true;
    if ((installed || {})[name] === true)
        return dropped ? "Removed" : "Installed";
    if (name === current)
        return "Installing";
    const t = targets || [];
    return !dropped && t.length > 0 && t.indexOf(name) < 0 ? "Held back" : "Waiting";
}

// The package installing now: the first of the pass's own targets, in the
// list's order, not done yet; "" when the targets are unknown, never a
// guess (CodeRabbit on #428).
function activePackage(rows, installed, targets) {
    const t = targets || [], inst = installed || {};
    if (t.length === 0)
        return "";
    for (const r of rows || [])
        if (!r.dropped && inst[r.name] !== true && t.indexOf(r.name) >= 0)
            return r.name;
    return "";
}

// The done line: "14 packages, 386 MB".
function doneLine(count, total) {
    const n = Number(count) || 0;
    const words = n + (n === 1 ? " package" : " packages");
    return (Number(total) || 0) > 0 ? words + ", " + bytesFine(total) : words;
}

// The done view's numbers from what was installed (Greptile on #428): a
// package the update held back (a kernel whose modules did not build) is
// counted apart and never said as installed.
function doneSummary(rows, installed) {
    const inst = installed || {};
    const done = (rows || []).filter(r => inst[r.name] === true);
    const left = (rows || []).length - done.length;
    const bytesDone = done.reduce((a, r) => a + (r.dropped ? 0 : Number(r.size) || 0), 0);
    return {
        big: left === 0 ? "Up to date" : "Updated",
        small: doneLine(done.length, bytesDone) + (left > 0 ? " · " + left + " not updated" : "")
    };
}

// A row in the done view.
function doneRow(row, installed) {
    if ((installed || {})[row.name] !== true)
        return "Not updated";
    return row.dropped ? "Removed" : "Installed";
}

// What the window shows, from the service: downloading or installing
// while its own update runs, done, the connection lost, another update
// running (read from its owner record), or ready.
function windowState(s) {
    const x = s || {};
    if (x.updating)
        return x.step === "install" || x.step === "snapshot" || x.step === "check" ? "installing" : "downloading";
    if (x.finished)
        return "done";
    // A live update elsewhere wins over an old error (CodeRabbit on #428).
    if (x.elsewhere)
        return "elsewhere";
    if (isOffline(x.error))
        return "offline";
    return "ready";
}

// The update lock's live holder (ADR 0368), from its owner record
// (`pid=N`, `start=T`) and that process's `/proc/PID/stat`: its pid when
// it runs and started then (not a zombie), else 0. A record a killed
// update left, or a pid used again since, is never running.
function ownerRunning(record, stat) {
    const field = k => {
        const m = String(record || "").match(new RegExp("^" + k + "=(\\d+)\\s*$", "m"));
        return m ? Number(m[1]) : -1;
    };
    const pid = field("pid"), start = field("start");
    const st = String(stat || "");
    const close = st.lastIndexOf(")");
    if (pid <= 0 || start < 0 || close < 0)
        return 0;
    const f = st.slice(close + 1).trim().split(/\s+/);
    if (f.length < 20 || Number(st.slice(0, st.indexOf(" "))) !== pid)
        return 0;
    const state = f[0], started = Number(f[19]);
    return started === start && "ZXx".indexOf(state) < 0 ? pid : 0;
}
