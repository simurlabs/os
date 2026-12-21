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

const n = (v, w) => v + " " + w + (v === 1 ? "" : "s");

// The processor's sockets, cores and threads: "2 sockets · 16 cores · 32
// threads"; each only when /proc/cpuinfo said it.
function cpuDetail(a) {
    const parts = [];
    if (a.cpu_sockets > 1)
        parts.push(n(a.cpu_sockets, "socket"));
    if (a.cpu_cores > 0)
        parts.push(n(a.cpu_cores, "core"));
    if (a.cores > 0)
        parts.push(n(a.cores, "thread"));
    return parts.join(" · ");
}

// The hypervisor as `systemd-detect-virt` names it, as people know it.
function hypervisor(id) {
    if (!id)
        return "";
    return ({ kvm: "KVM", qemu: "QEMU", xen: "Xen", vmware: "VMware", oracle: "VirtualBox", microsoft: "Hyper-V", parallels: "Parallels", bochs: "Bochs", bhyve: "bhyve", amazon: "Amazon EC2", google: "Google Compute Engine" })[id] || id;
}

const KINDS = { laptop: "Laptop", desktop: "Desktop", tablet: "Tablet", "all-in-one": "All-in-one", server: "Server" };

// Under the computer's name: what kind it is, or the virtual machine it is.
function computerDetail(a) {
    if (a.virtualization)
        return "Virtual machine · " + hypervisor(a.virtualization);
    return KINDS[a.chassis] || "";
}

// The graphics cards: [value, detail] each. With more than one, the cards
// that show the screens say so; a card drawn on the processor says that.
function graphics(a) {
    const gs = a.graphics || [];
    if (gs.length === 0)
        return (a.gpus || []).map(g => [g, ""]);
    return gs.filter(g => g.name).map(g => {
        const parts = [];
        if (g.vram_bytes > 0)
            parts.push(bytes(g.vram_bytes) + " own memory");
        if (gs.length > 1 && (g.screens || []).length > 0)
            parts.push(g.screens.length === 1 ? "shows " + g.screens[0] : "shows " + g.screens.join(", "));
        if (g.software)
            parts.push("drawn on the processor");
        return [g.name, parts.join(" · ")];
    });
}

function inches(v) {
    return v > 0 ? Math.round(v * 10) / 10 + "″" : "";
}

// The screens: [value, detail] each, the make and model, built-in and size
// under the mode.
function displays(a) {
    return (a.displays || []).filter(d => screen(d) !== "").map(d => [screen(d), [d.title || "", a.displays.length > 1 && (a.graphics || []).length > 1 ? d.name : "", d.builtin ? "built-in" : "", inches(d.inches)].filter(x => x !== "").join(" · ")]);
}

// The batteries: [value, detail] each: how much of its new capacity it
// still holds and its cycles; its maker, model and kind under it.
function batteries(a) {
    return (a.batteries || []).map(b => {
        const v = [b.health_percent !== null && b.health_percent !== undefined ? "Health " + b.health_percent + "%" : "", b.cycles > 0 ? n(b.cycles, "cycle") : ""].filter(x => x !== "").join(" · ");
        const d = [((b.maker || "") + " " + (b.model || "")).trim(), b.technology || ""].filter(x => x !== "").join(" · ");
        if (v !== "")
            return [v, d];
        if (d !== "")
            return [d, ""];
        // A battery that says only its charge and state keeps its row.
        const now = [b.charge_percent !== null && b.charge_percent !== undefined ? b.charge_percent + "% charged" : "", b.status || ""].filter(x => x !== "");
        return now.length > 0 ? [now[0], now.slice(1).join(" · ")] : [b.name || "", ""];
    }).filter(r => r[0] !== "");
}

function drives(a) {
    return (a.drives || []).filter(d => d.mount && d.total_bytes > 0).map(d => [d.mount, disk(d.free_bytes, d.total_bytes)]);
}

// Rows of one kind under one name: the name on the first (plural when
// there are several), the rest continue it. [name, value, detail, more].
function kind(one, many, items) {
    return items.map((it, i) => [i === 0 ? (items.length > 1 ? many : one) : "", it[0], it[1] || "", i > 0]);
}

// The rooms' groups: [{title, rows: [[name, value, detail, more], ...]}],
// each row only when the machine said it, each group only when it has a
// row. `more` rows continue the row above (a second screen, card or
// battery) and show no name of their own.
function groups(a) {
    if (!a)
        return [];
    const shell = a.version ? a.version + (a.quickshell_version ? " · Quickshell " + a.quickshell_version : "") : (a.quickshell_version ? "Quickshell " + a.quickshell_version : "");
    const one = (name, value, detail) => [[name, value || "", detail || "", false]];
    const gs = [
        {
            title: "This computer",
            rows: [
                ...one("Computer", a.model || (a.virtualization ? "Virtual machine" : (KINDS[a.chassis] || "")), a.model ? computerDetail(a) : hypervisor(a.virtualization)),
                ...one("Processor", a.cpu || "", cpuDetail(a)),
                ...kind("Graphics", "Graphics", graphics(a)),
                ...kind("Display", "Displays", displays(a)),
                ...kind("Battery", "Batteries", batteries(a)),
                ...kind("Drive", "Drives", drives(a)),
                ...one("Firmware", a.boot ? a.boot + (a.firmware_version ? " " + a.firmware_version : "") : ""),
                ...one("Architecture", a.architecture || "")
            ]
        },
        {
            title: "Software",
            rows: [
                ...one("Kernel", a.kernel || ""),
                ...one("Desktop shell", shell),
                ...one("Compositor", a.hyprland_version ? "Hyprland " + a.hyprland_version : ""),
                ...one("Packages", a.packages > 0 ? String(a.packages) : ""),
                ...one("Installed", date(a.installed_at)),
                ...one("Last update", date(a.updated_at))
            ]
        }
    ];
    return gs.map(g => ({ title: g.title, rows: g.rows.filter(r => r[1] !== "") })).filter(g => g.rows.length > 0);
}

// A short last word kept on the line before it ("Gen 10", "· 2×"), so a
// value that wraps never leaves it alone on a line.
function keep(v) {
    const s = String(v || "");
    const i = s.lastIndexOf(" ");
    return i > 0 && s.length - i - 1 <= 5 ? s.slice(0, i) + "\u00a0" + s.slice(i + 1) : s;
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
    add("Kind", a.virtualization ? "" : (KINDS[a.chassis] || ""));
    add("Virtual machine", hypervisor(a.virtualization));
    add("Processor", a.cpu ? a.cpu + (cpuDetail(a) !== "" ? ", " + cpuDetail(a).split(" · ").join(", ") : "") : "");
    if ((a.graphics || []).length > 0)
        a.graphics.forEach(g => add("Graphics", g.name ? g.name + [g.driver ? "driver " + g.driver : "", g.vram_bytes > 0 ? bytes(g.vram_bytes) + " own memory" : "", (g.screens || []).length > 0 ? "shows " + g.screens.join(" ") : "", g.boot ? "boot display" : "", g.software ? "drawn on the processor" : ""].filter(x => x !== "").map(x => ", " + x).join("") : ""));
    else
        add("Graphics", (a.gpus || []).join(", "));
    (a.displays || []).forEach(d => add("Display", (d.name ? d.name + " " : "") + d.width + "x" + d.height + (d.refresh > 0 ? " @ " + hz(d.refresh) : "") + (d.scale > 0 ? ", scale " + Math.round(d.scale * 100) / 100 : "") + (d.title ? ", " + d.title : "") + (d.builtin ? ", built-in" : "") + (d.inches > 0 ? ", " + Math.round(d.inches * 10) / 10 + " in" : "")));
    const mem = a.memory_available_bytes > 0 ? usage(a.memory_bytes - a.memory_available_bytes, a.memory_bytes) : null;
    add("Memory", mem ? mem.used + " used of " + mem.total : bytes(a.memory_bytes));
    add("Disk", disk(a.disk_free_bytes, a.disk_bytes));
    (a.drives || []).forEach(d => add("Drive", d.total_bytes > 0 ? d.mount + " " + disk(d.free_bytes, d.total_bytes) : ""));
    (a.batteries || []).forEach(b => add("Battery", [b.name || "", b.health_percent !== null && b.health_percent !== undefined ? "health " + b.health_percent + "%" : "", b.cycles > 0 ? n(b.cycles, "cycle") : "", b.charge_percent !== null && b.charge_percent !== undefined ? b.charge_percent + "% charged" : "", (b.status || "").toLowerCase(), ((b.maker || "") + " " + (b.model || "")).trim(), b.technology || ""].filter(x => x !== "").join(", ")));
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
