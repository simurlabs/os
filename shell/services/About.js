.pragma library

// The About room's words (ADR 0218, 0257), kept apart so they are tested
// without a screen (tests/shell_logic_test.sh). Every value comes from
// `simurvan system about`; what the machine did not say gives no row,
// never "unknown".

const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

// 16514838528 → "15.4 GB"; binary units, as a file manager counts them.
function bytes(n) {
    if (!(n > 0))
        return "";
    const units = ["B", "KB", "MB", "GB", "TB"];
    let i = 0;
    while (n >= 1024 && i < units.length - 1) {
        n /= 1024;
        i++;
    }
    return (n >= 100 || i === 0 ? Math.round(n) : Math.round(n * 10) / 10) + " " + units[i];
}

// Seconds → "3 days, 4 hours", "2 hours, 5 minutes", "12 minutes".
function uptime(s) {
    if (!(s >= 0))
        return "";
    const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
    const n = (v, w) => v + " " + w + (v === 1 ? "" : "s");
    if (d > 0)
        return n(d, "day") + (h > 0 ? ", " + n(h, "hour") : "");
    if (h > 0)
        return n(h, "hour") + (m > 0 ? ", " + n(m, "minute") : "");
    return n(m, "minute");
}

// The same, short, for the glance: "3 d 4 h", "2 h 5 min", "12 min".
function uptimeShort(s) {
    if (!(s >= 0))
        return "";
    const d = Math.floor(s / 86400), h = Math.floor(s % 86400 / 3600), m = Math.floor(s % 3600 / 60);
    if (d > 0)
        return d + " d" + (h > 0 ? " " + h + " h" : "");
    if (h > 0)
        return h + " h" + (m > 0 ? " " + m + " min" : "");
    return m + " min";
}

// The disk line: "120 GB free of 476 GB".
function disk(free, total) {
    if (!(total > 0))
        return "";
    return bytes(free) + " free of " + bytes(total);
}

// Unix time → "13 December 2026" (the clock's own zone); "" for none.
function date(s) {
    if (!(s > 0))
        return "";
    const d = new Date(s * 1000);
    return d.getDate() + " " + MONTHS[d.getMonth()] + " " + d.getFullYear();
}

// Unix time → "2026-12-13", for the copied text.
function isoDate(s) {
    if (!(s > 0))
        return "";
    const d = new Date(s * 1000);
    const p = v => (v < 10 ? "0" : "") + v;
    return d.getFullYear() + "-" + p(d.getMonth() + 1) + "-" + p(d.getDate());
}

// "testing" → "Testing"; only the channels Simurvan publishes.
function channel(c) {
    return ({ stable: "Stable", testing: "Testing", nightly: "Nightly" })[c] || "";
}

// "r1500.g0123abcd" → "1500 · 0123abcd"; anything else as it is.
function build(rev) {
    const m = /^r(\d+)\.g([0-9a-f]+)$/.exec(rev || "");
    return m ? m[1] + " · " + m[2] : (rev || "");
}

// The line under the name: the build and when it was made, else the
// os-release build ("rolling").
function buildLine(a) {
    if (!a)
        return "";
    const b = build(a.revision);
    const when = date(a.built_at);
    if (b !== "")
        return "Build " + b + (when !== "" ? ", " + when : "");
    return a.build ? "Build " + a.build : "";
}

// 143.97 → "144 Hz", 59.94 → "59.94 Hz".
function hz(r) {
    if (!(r > 0))
        return "";
    const whole = Math.round(r);
    return (Math.abs(r - whole) < 0.05 ? String(whole) : String(Math.round(r * 100) / 100)) + " Hz";
}

// One screen: "2880 × 1920 · 120 Hz · 2×".
function screen(d) {
    if (!d || !(d.width > 0) || !(d.height > 0))
        return "";
    const parts = [d.width + " × " + d.height];
    if (d.refresh > 0)
        parts.push(hz(d.refresh));
    if (d.scale > 0 && d.scale !== 1)
        parts.push(Math.round(d.scale * 100) / 100 + "×");
    return parts.join(" · ");
}

// What is used of what there is: {used: "3.2 GB", total: "15.4 GB",
// part: 0.2}, or null when the total is unknown.
function usage(used, total) {
    if (!(total > 0) || !(used >= 0) || used > total)
        return null;
    return { used: bytes(used), total: bytes(total), part: used / total };
}

// The three figures at a glance: memory, disk (of /) and how long it has
// been running. Each is [title, big, small, part (0..1, or -1 for none)];
// those the machine did not give are left out.
function glance(a) {
    if (!a)
        return [];
    const out = [];
    const mem = a.memory_available_bytes > 0 ? usage(a.memory_bytes - a.memory_available_bytes, a.memory_bytes) : null;
    if (mem)
        out.push(["Memory", mem.used, "used of " + mem.total, mem.part]);
    else if (a.memory_bytes > 0)
        out.push(["Memory", bytes(a.memory_bytes), "installed", -1]);
    const dsk = a.disk_bytes > 0 && a.disk_free_bytes >= 0 ? usage(a.disk_bytes - a.disk_free_bytes, a.disk_bytes) : null;
    if (dsk)
        out.push(["Disk", dsk.used, "used of " + dsk.total, dsk.part]);
    if (a.uptime_seconds > 0)
        out.push(["Running for", uptimeShort(a.uptime_seconds), a.hostname ? "as " + a.hostname : "since it started", -1]);
    return out;
}

function threads(a) {
    return a.cpu ? a.cpu + (a.cores > 0 ? " · " + a.cores + (a.cores === 1 ? " thread" : " threads") : "") : "";
}

function screens(a) {
    return (a.displays || []).map(d => screen(d) + (d.title ? " · " + d.title : "")).filter(s => s !== "");
}

// The rooms' groups: [{title, rows: [[name, value], ...]}], each row only
// when the machine said it, each group only when it has a row.
function groups(a) {
    if (!a)
        return [];
    const shell = a.version ? a.version + (a.quickshell_version ? " · Quickshell " + a.quickshell_version : "") : (a.quickshell_version ? "Quickshell " + a.quickshell_version : "");
    const gs = [
        {
            title: "This computer",
            rows: [
                ["Computer", a.model || ""],
                ["Processor", threads(a)],
                ["Graphics", (a.gpus || []).join(", ")],
                ...screens(a).map((v, i, all) => [all.length > 1 ? "Display " + (i + 1) : "Display", v]),
                ["Firmware", a.boot ? a.boot + (a.firmware_version ? " " + a.firmware_version : "") : ""],
                ["Architecture", a.architecture || ""]
            ]
        },
        {
            title: "Software",
            rows: [
                ["Kernel", a.kernel || ""],
                ["Desktop shell", shell],
                ["Compositor", a.hyprland_version ? "Hyprland " + a.hyprland_version : ""],
                ["Packages", a.packages > 0 ? String(a.packages) : ""],
                ["Installed", date(a.installed_at)],
                ["Last update", date(a.updated_at)]
            ]
        }
    ];
    return gs.map(g => ({ title: g.title, rows: g.rows.filter(r => r[1] !== "") })).filter(g => g.rows.length > 0);
}

// Kept for ADR 0218's callers: every row in one list.
function rows(a) {
    return [].concat(...groups(a).map(g => g.rows));
}

// Everything as plain text, to paste into a bug report: one "Name: value"
// line each, dates as YYYY-MM-DD, no machine name.
function text(a) {
    if (!a)
        return "";
    const ch = channel(a.channel);
    const head = (a.system || "Simurvan") + (a.version ? " " + a.version : "") + (ch !== "" ? " (" + ch.toLowerCase() + ")" : "");
    const out = [head];
    if (a.revision)
        out.push("Build: " + a.revision + (a.built_at > 0 ? ", " + isoDate(a.built_at) : ""));
    else if (a.build)
        out.push("Build: " + a.build);
    const add = (k, v) => {
        if (v !== "")
            out.push(k + ": " + v);
    };
    add("Computer", a.model || "");
    add("Processor", threads(a));
    add("Graphics", (a.gpus || []).join(", "));
    (a.displays || []).forEach(d => add("Display", (d.name ? d.name + " " : "") + d.width + "x" + d.height + (d.refresh > 0 ? " @ " + hz(d.refresh) : "") + (d.scale > 0 ? ", scale " + Math.round(d.scale * 100) / 100 : "") + (d.title ? ", " + d.title : "")));
    const mem = a.memory_available_bytes > 0 ? usage(a.memory_bytes - a.memory_available_bytes, a.memory_bytes) : null;
    add("Memory", mem ? mem.used + " used of " + mem.total : bytes(a.memory_bytes));
    add("Disk", disk(a.disk_free_bytes, a.disk_bytes));
    add("Firmware", a.boot ? a.boot + (a.firmware_version ? " " + a.firmware_version : "") : "");
    add("Architecture", a.architecture || "");
    add("Kernel", a.kernel || "");
    add("Desktop shell", a.version ? a.version + (a.quickshell_version ? ", Quickshell " + a.quickshell_version : "") : "");
    add("Compositor", a.hyprland_version ? "Hyprland " + a.hyprland_version : "");
    add("Packages", a.packages > 0 ? String(a.packages) : "");
    add("Installed", isoDate(a.installed_at));
    add("Last update", isoDate(a.updated_at));
    add("Uptime", a.uptime_seconds > 0 ? uptime(a.uptime_seconds) : "");
    return out.join("\n") + "\n";
}
