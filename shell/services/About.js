.pragma library

// The About panel's words (ADR 0218), kept apart so they are tested
// without a screen (tests/shell_logic_test.sh).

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

// The disk line: "120 GB free of 476 GB".
function disk(free, total) {
    if (!(total > 0))
        return "";
    return bytes(free) + " free of " + bytes(total);
}

// The rows, [title, value], leaving out what the machine did not say.
function rows(a) {
    if (!a)
        return [];
    const out = [
        ["Computer", a.model || ""],
        ["Processor", a.cpu ? a.cpu + (a.cores > 0 ? " · " + a.cores + (a.cores === 1 ? " thread" : " threads") : "") : ""],
        ["Memory", bytes(a.memory_bytes)],
        ["Graphics", (a.gpus || []).join(", ")],
        ["Disk", disk(a.disk_free_bytes, a.disk_bytes)],
        ["Kernel", a.kernel || ""],
        ["Firmware", a.boot ? a.boot + (a.firmware_version ? " " + a.firmware_version : "") : ""],
        ["Name", a.hostname || ""],
        ["Running for", a.uptime_seconds > 0 ? uptime(a.uptime_seconds) : ""]
    ];
    return out.filter(r => r[1] !== "");
}

// Everything as plain text, to paste into a bug report.
function text(a) {
    if (!a)
        return "";
    const head = (a.system || "Simurvan") + (a.version ? " " + a.version : "") + (a.build ? " (" + a.build + ")" : "");
    return [head].concat(rows(a).map(r => r[0] + ": " + r[1])).concat(a.architecture ? ["Architecture: " + a.architecture] : []).join("\n") + "\n";
}
