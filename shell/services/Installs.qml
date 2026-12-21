pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// The Simurvan menu's Install tab (ADR 0234, ADR 0258): the list of apps
// to add with one tap, from `simurvan apps list --json` (what is
// installed, the size of the rest); any package of the enabled
// repositories, found with `simurvan apps search --json` (an index the
// command keeps, never pacman on a key); what installing one brings or
// removing it frees, `simurvan apps info --json`; what the person
// installed, `simurvan apps mine --json`. One job at a time through
// `pkexec simurvan apps add|remove`, whose lines show as it goes. Nothing
// here reads pacman or a file itself.
Singleton {
    id: root

    property var sections: []
    property var apps: []
    property bool loaded: false
    // The job running: { id, verb, title, kind } (verb "add" or "remove",
    // kind "app" for the list's, "package" for any other), else null.
    property var job: null
    // Its last line, as the command says it.
    property string line: ""
    // The last job's ending: "" while none, else a sentence.
    property string done: ""
    property bool failed: false
    // While the job only waits for the password it can be called off:
    // nothing has been changed yet.
    readonly property bool cancellable: root.job !== null && root.waiting
    property bool waiting: false

    // The repositories' search: the words asked, the results for them
    // ({ name, repo, version, about, size, installed, app, curated }),
    // how many answered in all, and its state: "" (no words), "searching",
    // "ok", "nodb" (never synced) or "failed".
    property string query: ""
    property var found: []
    property string foundFor: ""
    property int total: 0
    property string findState: ""
    property bool online: true
    // A pacman holding its lock, said; "" when none does.
    property string busy: ""

    // Installed by you: { name, title, version, about, size, app, curated }.
    property var mine: []
    property bool mineLoaded: false

    // The package being asked about before its install or removal:
    // `simurvan apps info --json` with the verb, else null while it is read.
    property var info: null
    property string asking: ""
    property string askVerb: ""

    function inSection(id) {
        return root.apps.filter(a => a.section === id);
    }
    function find(id) {
        return root.apps.find(a => a.id === id) || null;
    }
    function count(id) {
        return root.apps.filter(a => a.section === id && a.installed).length;
    }
    // The list's apps that answer the words: every word in its name, what
    // it is, its id or a package; the name's start first.
    function match(q) {
        const words = q.toLowerCase().split(/\s+/).filter(w => w !== "");
        if (words.length === 0)
            return [];
        const hit = root.apps.filter(a => {
            const hay = (a.title + " " + a.about + " " + a.id + " " + (a.packages || []).join(" ")).toLowerCase();
            return words.every(w => hay.indexOf(w) >= 0);
        });
        const w0 = words[0];
        const rank = a => a.title.toLowerCase().startsWith(w0) || a.id.startsWith(w0) ? 0 : 1;
        return hit.sort((a, b) => rank(a) - rank(b) || a.title.localeCompare(b.title));
    }

    function refresh() {
        lister.running = true;
        // The index made now if the databases changed, so the first
        // search after an update is as quick as the rest.
        if (!indexer.running)
            indexer.running = true;
    }
    function loadMine() {
        if (!mineReader.running)
            mineReader.running = true;
    }
    // Words typed: searched once the typing rests (a tenth of a second),
    // the newest words only; the results so far stay until theirs come.
    function search(q) {
        root.query = q;
        if (q.trim() === "") {
            debounce.stop();
            root.found = [];
            root.foundFor = "";
            root.total = 0;
            root.findState = "";
            return;
        }
        root.findState = "searching";
        debounce.restart();
    }
    function runSearch() {
        if (root.query.trim() === "")
            return;
        if (finder.running) {
            finder.again = true;
            return;
        }
        finder.words = root.query.trim();
        finder.command = ["simurvan", "apps", "search", "--json", "--limit", "40", "--"].concat(finder.words.split(/\s+/));
        finder.running = true;
    }

    function add(id) {
        const a = root.find(id);
        if (a)
            root.start({ id: id, verb: "add", title: a.title, kind: "app" }, ["pkexec", "simurvan", "apps", "add", id]);
    }
    function remove(id) {
        const a = root.find(id);
        if (a)
            root.start({ id: id, verb: "remove", title: a.title, kind: "app" }, ["pkexec", "simurvan", "apps", "remove", id]);
    }
    // Before a package's install or removal: what it brings or frees.
    function ask(name, verb) {
        if (root.job !== null)
            return;
        root.info = null;
        root.asking = name;
        root.askVerb = verb;
        reader.command = ["simurvan", "apps", "info", "--json", "--", name];
        reader.running = true;
    }
    function dismiss() {
        reader.running = false;
        root.info = null;
        root.asking = "";
        root.askVerb = "";
    }
    // The package asked about, installed or removed as asked.
    function confirm() {
        const i = root.info;
        if (!i || root.job !== null)
            return;
        const verb = root.askVerb;
        root.dismiss();
        root.start({ id: i.name, verb: verb, title: i.name, kind: "package" }, ["pkexec", "simurvan", "apps", verb, "--package", i.name]);
    }
    function start(job, command) {
        if (root.job !== null)
            return;
        root.job = job;
        root.waiting = true;
        root.line = "Asking for your password";
        root.done = "";
        root.failed = false;
        worker.command = command;
        worker.running = true;
    }
    // Called off while the password is asked: pkexec stops, nothing ran.
    function cancel() {
        if (!root.cancellable)
            return;
        worker.cancelled = true;
        worker.running = false;
    }

    Timer {
        id: debounce
        interval: 100
        onTriggered: root.runSearch()
    }

    Process {
        id: lister
        command: ["simurvan", "apps", "list", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    root.sections = d.sections || [];
                    root.apps = d.apps || [];
                    root.loaded = true;
                } catch (e) {
                    root.loaded = true;
                }
            }
        }
    }

    Process {
        id: indexer
        command: ["simurvan", "apps", "index"]
    }

    Process {
        id: finder
        property string words: ""
        property bool again: false
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    // Words changed meanwhile: these results are stale.
                    if (finder.words !== root.query.trim())
                        return;
                    root.found = d.results || [];
                    root.total = d.total || 0;
                    root.online = d.online !== false;
                    root.busy = d.busy || "";
                    root.foundFor = finder.words;
                    root.findState = d.state === "nodb" ? "nodb" : "ok";
                } catch (e) {
                    if (finder.words === root.query.trim())
                        root.findState = "failed";
                }
            }
        }
        onExited: (code, status) => {
            if (finder.again || finder.words !== root.query.trim()) {
                finder.again = false;
                Qt.callLater(root.runSearch);
            } else if (code !== 0 && root.findState === "searching")
                root.findState = "failed";
        }
    }

    Process {
        id: reader
        command: []
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const d = JSON.parse(text);
                    if (d.name === root.asking)
                        root.info = d;
                } catch (e) {}
            }
        }
        onExited: (code, status) => {
            // pacman could not say: asked again by the person, not here.
            if (code !== 0 && root.asking !== "" && root.info === null)
                root.info = { name: root.asking, failed: true };
        }
    }

    Process {
        id: mineReader
        command: ["simurvan", "apps", "mine", "--json"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    root.mine = JSON.parse(text) || [];
                } catch (e) {}
                root.mineLoaded = true;
            }
        }
    }

    Process {
        id: worker
        property bool cancelled: false
        command: []
        stdout: SplitParser {
            onRead: data => {
                const l = data.trim();
                if (l !== "") {
                    root.line = l;
                    root.waiting = false;
                }
            }
        }
        stderr: SplitParser {
            onRead: data => {
                const l = data.trim();
                if (l !== "") {
                    root.line = l;
                    root.waiting = false;
                }
            }
        }
        onExited: (code, status) => {
            const name = root.job ? root.job.title : "";
            const adding = root.job && root.job.verb === "add";
            // pkexec: 126 the password was not given, 127 not allowed.
            if (worker.cancelled) {
                root.failed = false;
                root.done = "Called off: nothing was changed";
            } else if (code === 0) {
                root.failed = false;
                root.done = name + (adding ? " is installed" : " is removed");
            } else if (code === 126 || code === 127) {
                root.failed = true;
                root.done = "Not changed: no password was given";
            } else {
                root.failed = true;
                root.done = (adding ? "Could not install " : "Could not remove ") + name + (root.line !== "" ? ": " + root.line : "");
            }
            worker.cancelled = false;
            root.waiting = false;
            root.job = null;
            root.refresh();
            root.loadMine();
            if (root.query.trim() !== "")
                root.runSearch();
        }
    }

    Component.onCompleted: refresh()
}
