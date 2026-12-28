.pragma library

// When the shell may write a user layer (ADR 0353, review on #413): only
// once its file was read, so a choice merges into what the user wrote.
// Plain functions, so tests/shell_bar_clock_test.sh runs them with node.
//
// A layer file's read state: "loading" until the first read ends;
// "ready" (a JSON object, its keys known), "missing" (no file: the layer
// is empty), "broken" (there, but not a JSON object) or "unreadable"
// (there, but denied, not a file, or failed otherwise).

// A file's text read: { state, data }.
function parse(text) {
    try {
        const o = JSON.parse(text);
        if (o && typeof o === "object" && !Array.isArray(o))
            return { state: "ready", data: o };
    } catch (e) {}
    return { state: "broken", data: {} };
}

// A failed read: missing only when the file is not there (`notFound` is
// FileViewError.FileNotFound); any other failure leaves it unreadable.
function afterFail(error, notFound) {
    return error === notFound ? "missing" : "unreadable";
}

// What a write does in a state: "write", "wait" (for the first read) or
// "refuse" (the user's file is there and was not understood).
function decide(state) {
    if (state === "ready" || state === "missing") return "write";
    if (state === "loading") return "wait";
    return "refuse";
}
