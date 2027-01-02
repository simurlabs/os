pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import "CatalogLogic.js" as Logic

// "More themes" (ADR 0420 section 3): the community themes' catalog, as
// `simurvan theme catalog --json` gives it, page by page, and installing
// one with `simurvan theme install <name> --progress`, then wearing it
// with `simurvan theme set`. The network is asked only while the page is
// open and only by the backend (at most once an hour); each page shows
// first from what is kept on disk, so it opens at once, offline too.
// Nothing here looks at files itself.
Singleton {
    id: root

    // What is asked: words, All/Dark/Light, the sort.
    property string query: ""
    property string mode: ""
    property string sort: "stars"
    // What came: the cards so far, how many the catalog has for the ask,
    // and whether the copy is older than an hour (the network failed).
    property var entries: []
    property int total: 0
    property bool stale: false
    property bool loaded: false
    property bool loading: false
    // The backend failed with nothing kept: the page says it cannot reach
    // the catalog.
    property bool unreachable: false

    // The chosen card's large preview (1200 px), by its name: only what
    // was fetched, so one that failed is asked again when chosen again.
    // Read and written through Logic.previewOf and Logic.withPreview, by
    // a theme's own name only (Greptile on #520).
    property var previews: Logic.withPreview(null, "", "")
    // The card whose preview was asked last: fetched once the one being
    // fetched is done, so moving on mid-download never loses it.
    property string wantPreview: ""
    // A page asked while another is being read: asked once that one is
    // done, so the ask being read is never overwritten and its answer is
    // never shown under new words (Greptile on #520); -1 when none.
    property int queued: -1
    // The next page, asked while a page is being read: asked once that
    // one is done, so browsing never stops at the last card (Greptile on
    // #520).
    property bool wantMore: false

    // One install at a time: its name, its job (installing, wearing,
    // done, failed), its share of the download, the theme's name once
    // installed.
    property string installing: ""
    property string job: ""
    property real share: -1
    property string worn: ""
    property string failure: ""

    // The ask changed: from the first page again, after the typing rests.
    function ask(q, m, s) {
        if (q === root.query && m === root.mode && s === root.sort && root.loaded)
            return;
        root.query = q;
        root.mode = m;
        root.sort = s;
        settle.restart();
    }
    // Each time the page opens: the saved cards show at once and are read
    // again, so a catalog reached since, or a theme installed elsewhere,
    // shows (Greptile on #520).
    function open() {
        if (!settle.running)
            root.fetch(0);
    }
    function fetch(offset) {
        // A new first page: a next page asked for the old one is not.
        if (offset === 0)
            root.wantMore = false;
        if (lister.running) {
            root.queued = offset;
            return;
        }
        lister.offset = offset;
        lister.phase = "offline";
        lister.want = [root.query, root.mode, root.sort].join("\u0001");
        lister.command = Logic.args(root.query, root.mode, root.sort, offset, true);
        root.loading = true;
        lister.running = true;
    }
    // Two rows from the end: the next page.
    function more() {
        if (root.entries.length >= root.total)
            return;
        if (lister.running) {
            root.wantMore = true;
            return;
        }
        root.fetch(root.entries.length);
    }

    function preview(slug) {
        root.wantPreview = slug || "";
        if (!slug || Logic.previewOf(root.previews, slug) !== "" || previewer.running)
            return;
        previewer.slug = slug;
        previewer.command = ["simurvan", "theme", "catalog", "--preview", slug];
        previewer.running = true;
    }

    // `installed`: the card's installed theme's name, when it is; that
    // one is worn as it is, not installed again.
    function install(slug, installed) {
        if (!slug || installer.running || setter.running)
            return;
        root.installing = slug;
        root.share = -1;
        root.worn = "";
        root.failure = "";
        const cmd = Logic.wearCommand(slug, installed);
        if (cmd[2] === "set") {
            root.worn = installed;
            root.job = "wearing";
            setter.command = cmd;
            setter.running = true;
            return;
        }
        root.job = "installing";
        installer.command = cmd;
        installer.running = true;
    }

    Timer {
        id: settle
        interval: 160
        onTriggered: root.fetch(0)
    }

    Process {
        id: lister
        property int offset: 0
        // offline: the copy kept on disk; online: the same page asked of
        // the network with its previews.
        property string phase: "offline"
        property string want: ""
        stdout: StdioCollector {
            onStreamFinished: {
                // The ask changed meanwhile: not this one's cards.
                if (lister.want !== [root.query, root.mode, root.sort].join("\u0001"))
                    return;
                const pg = Logic.page(text);
                if (!pg)
                    return;
                root.entries = Logic.merged(root.entries, pg, lister.offset);
                root.total = pg.total || 0;
                root.stale = pg.stale === true;
                root.loaded = true;
                root.unreachable = false;
            }
        }
        onExited: (code, status) => {
            const current = lister.want === [root.query, root.mode, root.sort].join("\u0001");
            if (current && lister.phase === "offline") {
                // Then the network, for this page and its previews.
                lister.phase = "online";
                lister.command = Logic.args(root.query, root.mode, root.sort, lister.offset, false);
                lister.running = true;
                return;
            }
            // The page asked meanwhile, now.
            if (root.queued >= 0) {
                const next = root.queued;
                root.queued = -1;
                root.fetch(next);
                return;
            }
            if (!current) {
                root.fetch(0);
                return;
            }
            root.loading = false;
            if (code !== 0 && root.entries.length === 0)
                root.unreachable = true;
            if (root.wantMore) {
                root.wantMore = false;
                root.more();
            }
        }
    }

    Process {
        id: previewer
        property string slug: ""
        stdout: StdioCollector {
            onStreamFinished: {
                root.previews = Logic.withPreview(root.previews, previewer.slug, text.trim());
            }
        }
        // The card chosen meanwhile, now.
        onExited: (code, status) => {
            if (root.wantPreview !== "" && root.wantPreview !== previewer.slug)
                Qt.callLater(() => root.preview(root.wantPreview));
        }
    }

    Process {
        id: installer
        stdout: StdioCollector {
            id: said
        }
        stderr: SplitParser {
            onRead: line => {
                const s = Logic.progressOf(line);
                if (s >= 0)
                    root.share = s;
                else if (line.startsWith("error: "))
                    root.failure = line.slice(7);
            }
        }
        onExited: (code, status) => {
            const name = Logic.installedName(said.text);
            if (code !== 0 || name === "") {
                root.job = "failed";
                return;
            }
            root.worn = name;
            root.job = "wearing";
            setter.command = ["simurvan", "theme", "set", name];
            setter.running = true;
        }
    }

    Process {
        id: setter
        onExited: (code, status) => {
            root.job = code === 0 ? "done" : "failed";
            // The card says it is installed now.
            root.entries = root.entries.map(e => e.slug === root.installing ? Object.assign({}, e, {
                installed: root.worn
            }) : e);
        }
    }
}
