.pragma library

// Default apps (ADR 0259): what a `simurvan defaults` call ended with, read
// in one place for the list and for a choice. Pure, so it is checked with
// node in tests/shell_logic_test.sh.

// A call's own words for what went wrong ("error: " taken off), or
// `fallback` when it said nothing.
function errorWords(err, fallback) {
    const words = String(err || "").trim().replace(/^error: /, "");
    return words || fallback;
}

// `simurvan defaults list --json`'s end: { rows, failed }. Rows only when
// the call finished well with a list; otherwise rows is null and failed
// says why, so the page never waits on a list that is not coming.
function readList(code, out, err) {
    if (code !== 0)
        return { rows: null, failed: errorWords(err, "Reading the apps installed was stopped") };
    try {
        const rows = JSON.parse(out);
        if (Array.isArray(rows))
            return { rows: rows, failed: "" };
    } catch (e) {}
    return { rows: null, failed: "The list of apps installed could not be read" };
}
