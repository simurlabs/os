.pragma library

// What the Sound panel says (ADR 0213), as plain functions so
// tests/shell_logic_test.sh runs them without Quickshell or PipeWire.

// A device's kind, from what PipeWire says of it: its form factor, its
// bus, else its name.
function kindOf(props, description, isSink) {
    const p = props || {};
    const f = String(p["device.form_factor"] || "").toLowerCase();
    const d = String(description || "").toLowerCase();
    if (!isSink)
        return "mic";
    if (f === "headphone" || f === "headset" || f === "hands-free" || d.indexOf("headphone") >= 0 || d.indexOf("headset") >= 0 || d.indexOf("buds") >= 0)
        return "headphones";
    if (d.indexOf("hdmi") >= 0 || d.indexOf("displayport") >= 0 || f === "tv" || f === "monitor")
        return "display";
    return "speaker";
}

// What the output row is called: what it is, not "Speakers" for headphones.
function outputTitle(kind) {
    return ({ "headphones": "Headphones", "display": "Display" })[kind] || "Speakers";
}

// The icon for a kind; a display plays through its own speaker.
function iconOf(kind) {
    return ({ "headphones": "headphones", "display": "speaker", "mic": "mic" })[kind] || "volume";
}

// A device's name a person reads: PipeWire's long words for the same thing
// taken off ("Built-in Audio Analog Stereo" is "Built-in Audio").
function shortName(description) {
    let s = String(description || "").trim();
    s = s.replace(/\s+(Analog|Digital)\s+(Stereo|Surround[\s\d.]*|Mono)$/i, "");
    s = s.replace(/\s+(Stereo|Mono)$/i, "");
    return s === "" ? "Unknown device" : s;
}

// The line under the device's name: the level and who is playing.
function summary(volume, muted, apps) {
    if (muted)
        return "Muted. M turns it back on.";
    const level = Math.round(volume * 100) + "%";
    if (apps <= 0)
        return level + " · nothing playing";
    return level + " · " + (apps === 1 ? "1 app playing" : apps + " apps playing");
}

// Who is listening to the microphone, in words; "" when nobody is.
function micUsers(names) {
    const seen = [];
    for (const n of names || []) {
        const s = String(n || "").trim();
        if (s !== "" && seen.indexOf(s) < 0)
            seen.push(s);
    }
    if (seen.length === 0)
        return "";
    if (seen.length === 1)
        return "Microphone in use by " + seen[0];
    if (seen.length === 2)
        return "Microphone in use by " + seen[0] + " and " + seen[1];
    return "Microphone in use by " + seen.length + " apps";
}

// How many of n cells a peak lights, on a decibel scale from -50 dB: the
// way an ear hears it, so quiet speech still moves the meter.
function peakCells(peak, n) {
    if (!(peak > 0))
        return 0;
    const db = 20 * Math.log(Math.min(1, peak)) / Math.LN10;
    return Math.max(0, Math.min(n, Math.round((db + 50) / 50 * n)));
}

// ADR 0288: the level a peak shows on the panel's wave, 0..1: decibels
// from -30, cubed, so music, which peaks mostly between -12 and -3 dB,
// rises and falls across the whole height instead of standing at the top.
function waveLevel(peak) {
    if (!(peak > 0))
        return 0;
    const db = 20 * Math.log(Math.min(1, peak)) / Math.LN10;
    const x = Math.max(0, Math.min(1, (db + 30) / 30));
    return x * x * x;
}

// ADR 0288: the wave's last n levels, oldest first, with v added as now.
function pushWave(levels, v, n) {
    const out = (levels || []).slice(Math.max(0, (levels || []).length - n + 1));
    out.push(Math.max(0, Math.min(1, v)));
    while (out.length < n)
        out.unshift(0);
    return out;
}

// ---- ADR 0293: the apps, each once.

// Which app a playback stream belongs to: the name a person sees (so two
// tabs of one browser, or a player that opens a second stream, are one
// app and never two rows of the same name), else its program, else the
// node's own name; in lower case.
function appKey(props, fallback) {
    const p = props || {};
    return String(p["application.name"] || p["application.process.binary"] || fallback || "").trim().toLowerCase();
}

// The streams as apps: each item { key, name, icon, media, muted } becomes
// one app { key, name, icon, medias (what plays, each once), members (the
// items' indexes), muted (every stream muted) }. Apps that sound come
// first, muted ones after; within each, the order they started in.
function groupApps(items) {
    // #347 review: no inherited keys, so an app called Constructor or
    // __proto__ is grouped like any other.
    const byKey = Object.create(null), order = [];
    (items || []).forEach((it, i) => {
        const k = it.key || "";
        if (!(k in byKey)) {
            byKey[k] = { key: k, name: it.name, icon: it.icon || "", medias: [], members: [], muted: true };
            order.push(k);
        }
        const g = byKey[k];
        g.members.push(i);
        if (!g.icon && it.icon)
            g.icon = it.icon;
        const m = String(it.media || "").trim();
        if (m !== "" && g.medias.indexOf(m) < 0)
            g.medias.push(m);
        g.muted = g.muted && !!it.muted;
    });
    const all = order.map(k => byKey[k]);
    return all.filter(g => !g.muted).concat(all.filter(g => g.muted));
}

// Texts once each, in order, without the empty ones.
function uniqueTexts(list) {
    const out = [];
    for (const t of list || []) {
        const m = String(t === undefined || t === null ? "" : t).trim();
        if (m !== "" && out.indexOf(m) < 0)
            out.push(m);
    }
    return out;
}

// The quiet words after an app's name: what plays, and how many more.
function appDetail(medias) {
    const m = medias || [];
    if (m.length === 0)
        return "";
    return m[0] + (m.length > 1 ? " +" + (m.length - 1) : "");
}

// One app's level from its streams' (0..1.5 each): the loudest, so the
// slider never claims less than the app can play.
function groupLevel(volumes) {
    let v = 0;
    for (const x of volumes || [])
        if (x > v)
            v = x;
    return v;
}

// The glow under an app's slider, 0..1, every 50 ms: it rises with the
// sound at once and falls back softly; with reduced motion it only shows
// the level, with no fall.
function pulseStep(prev, level, reduced) {
    const l = Math.max(0, Math.min(1, level || 0));
    if (reduced)
        return l;
    const fall = (prev || 0) * 0.82;
    return l > fall ? l : (fall < 0.01 ? 0 : fall);
}

// ADR 0293: what the microphone test says, from its raw peaks (0..1) over
// the last two seconds: "Microphone is muted"; "Say something" until a
// voice reaches -40 dB; "Too loud" when a peak reaches the top (-1 dB,
// where it clips); else "Sounds good".
function micVerdict(peaks, muted) {
    if (muted)
        return "Microphone is muted";
    let top = 0;
    for (const p of peaks || [])
        if (p > top)
            top = p;
    if (top >= 0.891)
        return "Too loud";
    if (top >= 0.01)
        return "Sounds good";
    return "Say something";
}
