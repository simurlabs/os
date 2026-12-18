.pragma library

// The Time zone panel's search (ADR 0218), kept apart so it is tested
// without a screen (tests/shell_logic_test.sh).

// "Asia/Tehran" → "Tehran", "America/Argentina/Buenos_Aires" → "Buenos Aires".
function city(zone) {
    const parts = String(zone || "").split("/");
    return parts[parts.length - 1].replace(/_/g, " ");
}

// "Asia/Tehran" → "Asia"; "UTC" → "".
function region(zone) {
    const parts = String(zone || "").split("/");
    return parts.length > 1 ? parts.slice(0, -1).join(" / ").replace(/_/g, " ") : "";
}

// The zones that match what was typed, cities that start with it first,
// at most `max`. Spaces match underscores ("new york" finds New_York).
// Nothing typed: the zone in use, then its neighbours in its region.
function search(zones, query, max, current) {
    const q = String(query || "").trim().toLowerCase().replace(/\s+/g, "_");
    const list = zones || [];
    if (q === "") {
        const reg = current && current.indexOf("/") > 0 ? current.slice(0, current.lastIndexOf("/") + 1) : "";
        const near = list.filter(z => z !== current && reg !== "" && z.startsWith(reg));
        return (list.indexOf(current) >= 0 ? [current] : []).concat(near).slice(0, max);
    }
    const starts = [], has = [];
    for (const z of list) {
        const l = z.toLowerCase();
        const c = city(z).toLowerCase().replace(/ /g, "_");
        if (c.startsWith(q))
            starts.push(z);
        else if (l.indexOf(q) >= 0)
            has.push(z);
    }
    return starts.concat(has).slice(0, max);
}

