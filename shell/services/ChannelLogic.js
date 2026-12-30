.pragma library
// What a channel's box says (ADR 0374), from what `simurvan channel peek`
// read: a heading, a few short lines, and the button's words ("" for no
// button). Plain words, the version first; nothing installed is ever
// taken back, so a channel behind this machine says it waits.

var titles = { stable: "Stable", rc: "Release candidate", edge: "Edge" };
var about = {
    stable: "Finished releases only",
    rc: "The next version, before its release",
    edge: "Every change, the day it is made"
};

function box(id, here, p, reading) {
    var title = titles[id] || id;
    if (reading)
        return { head: "Reading " + title, lines: [], go: "" };
    // A read that failed (offline, a server error) ends: said, no button,
    // the reason under it.
    if (p && p.failed)
        return { head: "Could not read " + title, lines: [], go: "" };
    if (!p || p.published === undefined)
        return { head: "Reading " + title, lines: [], go: "" };
    if (!p.published)
        return {
            head: id === "rc" ? "No release candidate now" : title + " has no Simurvan yet",
            lines: id === "rc" ? ["One is named before each release"] : [],
            go: ""
        };
    var v = "Simurvan " + p.version;
    if (here)
        return { head: v, lines: [about[id] || ""], go: "" };
    if (p.then === "newer")
        return {
            head: v,
            lines: [about[id] || "", "A snapshot of this system is kept first"],
            go: "Switch and update"
        };
    if (p.then === "older")
        return {
            head: title + " is " + p.version + " · you have " + p.have,
            lines: ["Nothing is taken back", "You move on when " + title + " reaches " + p.have],
            go: "Switch"
        };
    return { head: v, lines: [about[id] || ""], go: "Switch" };
}
