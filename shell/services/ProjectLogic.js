.pragma library

// The New project panel (ADR 0230): what it says and where its keys go.
// Pure functions over plain values: panels/project/ProjectPage.qml hands
// them what `simurvan project suggest` and `simurvan project folder` said,
// the projects of `simurvan project list` and the text typed, and
// tests/shell_project_test.sh runs them with node.

// A folder's name as a project name: a-z, 0-9 and "-", at most 32, never
// starting or ending with "-" (validate.rs: is_project_name).
function slug(path) {
    var base = String(path || "").replace(/\/+$/, "").split("/").pop() || "";
    return base.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 32).replace(/-+$/, "");
}
function validName(n) {
    return /^[a-z0-9-]{1,32}$/.test(n) && n.charAt(0) !== "-" && n.charAt(n.length - 1) !== "-";
}

// "~" and "~/x" against home; anything else as typed.
function full(text, home) {
    var p = String(text || "").trim();
    if (p === "~") return home;
    if (p.indexOf("~/") === 0) return home + p.slice(1);
    return p;
}
// A path as it is said: home as "~".
function shown(path, home) {
    if (!home) return path;
    if (path === home) return "~";
    return path.indexOf(home + "/") === 0 ? "~" + path.slice(home.length) : path;
}
// Typed text is a path (not words to find a folder by).
function isPath(text) {
    var t = String(text || "").trim();
    return t.charAt(0) === "/" || t === "~" || t.indexOf("~/") === 0;
}
function base(path) { return String(path).replace(/\/+$/, "").split("/").pop() || path; }

// The rows: with nothing typed, every suggestion; words find a folder by
// its name or its path; a path keeps the folders under or beside it.
function rows(found, text, home) {
    var t = String(text || "").trim();
    var list = found || [];
    if (t === "") return list;
    if (isPath(t)) {
        var p = full(t, home);
        return list.filter(function (f) { return f.path.indexOf(p) === 0; });
    }
    var words = t.toLowerCase().split(/\s+/);
    return list.filter(function (f) {
        var hay = (shown(f.path, home) + " " + (f.project || "") + " " + (f.branch || "")).toLowerCase();
        return words.every(function (w) { return hay.indexOf(w) >= 0; });
    });
}

// 1 to 9 pick a row while nothing is typed; once something is, a digit is
// part of it ("app2", "~/code/v3").
function digitPick(digit, text, count) {
    if (String(text || "") !== "" || digit < 1 || digit > 9 || digit > count) return -1;
    return digit - 1;
}

// The folder the panel is about: a typed path is that path (its facts
// once `simurvan project folder` answered for it), else the row chosen.
function target(text, home, list, sel, about) {
    var t = String(text || "").trim();
    if (isPath(t)) {
        var p = full(t, home).replace(/(.)\/+$/, "$1");
        if (about && about.path.replace(/(.)\/+$/, "$1") === p)
            return { path: p, folder: about.folder, git: about.git, branch: about.branch, changed: about.changed, project: about.project };
        return { path: p, folder: null, git: false, branch: null, changed: null, project: null };
    }
    if (!list || list.length === 0) return null;
    return list[Math.max(0, Math.min(sel, list.length - 1))];
}

// When git last saw a change, in words: "changed 3 hours ago".
function ago(changed, now) {
    if (changed === null || changed === undefined) return "";
    var s = Math.max(0, Math.floor(now - changed));
    var n, unit;
    if (s < 60) return "changed just now";
    if (s < 3600) { n = Math.floor(s / 60); unit = "minute"; }
    else if (s < 86400) { n = Math.floor(s / 3600); unit = "hour"; }
    else if (s < 2 * 86400) return "changed yesterday";
    else if (s < 30 * 86400) { n = Math.floor(s / 86400); unit = "day"; }
    else if (s < 365 * 86400) { n = Math.floor(s / (30 * 86400)); unit = "month"; }
    else { n = Math.floor(s / (365 * 86400)); unit = "year"; }
    return "changed " + n + " " + unit + (n === 1 ? "" : "s") + " ago";
}

// The chips under the headline: [{ icon, text, tone }], tone "" | "ok" |
// "bad". Only what the machine said.
function chips(f, now) {
    if (!f) return [];
    if (f.folder === null) return [];
    if (f.folder === false) return [{ icon: "x", text: "No such folder", tone: "bad" }];
    var out = [];
    if (f.git) out.push({ icon: "git-branch", text: f.branch || "No branch yet", tone: "" });
    else out.push({ icon: "folder", text: "Folder, no git", tone: "" });
    var a = ago(f.changed, now);
    if (a !== "") out.push({ icon: "clock", text: a, tone: "" });
    if (f.project) out.push({ icon: "check", text: "Already a project", tone: "ok" });
    return out;
}

// What the name says, at once, before Add: "" when it is free.
function nameProblem(name, folderPath, projects, home) {
    var n = String(name || "").trim();
    if (n === "") return "Give it a name";
    if (!validName(n)) return "A name is a-z, 0-9 and -, up to 32, not starting or ending with -";
    var p = (projects || []).filter(function (x) { return x.name === n; })[0];
    if (p && p.path.replace(/\/+$/, "") !== String(folderPath || "").replace(/\/+$/, ""))
        return "“" + n + "” is already the project at " + shown(p.path, home);
    return "";
}

// What Enter does: { kind: "open", name } for a folder that is already a
// project, { kind: "add", name, path } when it can be one, else
// { kind: "stop", why } and nothing runs.
function enter(f, name, projects, home) {
    if (!f) return { kind: "stop", why: "folder" };
    if (f.project) return { kind: "open", name: f.project };
    if (f.folder === false) return { kind: "stop", why: "folder" };
    if (f.folder === null) return { kind: "stop", why: "wait" };
    if (nameProblem(name, f.path, projects, home) !== "") return { kind: "stop", why: "name" };
    return { kind: "add", name: String(name).trim(), path: f.path };
}

// The headline's button: "Add web", "Open site".
function action(f, name) {
    if (f && f.project) return "Open " + f.project;
    return "Add " + (String(name || "").trim() || "project");
}

// Tab on a typed path: the longest start every next folder shares, said
// with "~"; one folder is that folder. null when Tab adds nothing.
function complete(text, next, home) {
    if (!isPath(text) || !next || next.length === 0) return null;
    var pre = next[0];
    for (var i = 1; i < next.length; i++) {
        var j = 0;
        while (j < pre.length && j < next[i].length && pre.charAt(j) === next[i].charAt(j)) j++;
        pre = pre.slice(0, j);
    }
    if (pre.length <= full(text, home).length) return null;
    return String(text).trim().charAt(0) === "~" ? shown(pre, home) : pre;
}

// What `simurvan project add` said, in plain words.
function plainError(stderr, name, path, home) {
    var e = String(stderr || "").replace(/^error:\s*/m, "").trim();
    if (e === "") return "The project could not be added";
    if (/is not a folder/.test(e)) return shown(path, home) + " is not a folder";
    if (/is defined twice/.test(e)) return "“" + name + "” is already a project";
    if (/must be 1-32 chars/.test(e)) return "A name is a-z, 0-9 and -, up to 32";
    if (/could not write/.test(e)) return "Could not save it: " + e.replace(/^could not write [^:]*:\s*/, "");
    if (/could not read/.test(e)) return "Could not read your settings: " + e.replace(/^could not read [^:]*:\s*/, "");
    if (/not UTF-8/.test(e)) return "The folder's name has letters the settings cannot keep";
    return "Your settings have a mistake, so nothing was added: " + e.split("\n")[0];
}

// The keys at the panel's foot, as chords for KeyChord; `go` is what
// Enter does now ("open", "add" or "" for nothing).
function hints(text, count, go) {
    var h = [];
    if (String(text || "") === "" && count > 0) h.push([["1–" + Math.min(9, count)], "Pick"]);
    if (count > 1 && !isPath(text)) h.push([["↑↓"], "Move"]);
    if (isPath(text)) h.push([["Tab"], "Complete"]);
    if (go === "open") h.push([["Enter"], "Open"]);
    else if (go === "add") h.push([["Enter"], "Add and open"]);
    h.push([["Esc"], String(text || "") !== "" ? "Clear" : "Close"]);
    return h;
}
