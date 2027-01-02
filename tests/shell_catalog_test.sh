#!/usr/bin/env bash
# More themes (ADR 0420 section 3), as the files have them: the menu's
# entry in the one list of actions (group Style, shell:menu catalog); its
# page in shell/launcher/catalog/ with its section.json; a card of its
# own about three quarters of the screen, clamped, while the menu's card
# keeps its size; the grid of cards (480 px preview, name, author, a strip
# of colours from the palette), the chosen theme large (1200 px preview,
# readability badge, size, licence, repository, source line); search,
# All/Dark/Light, the sorts; Enter installs with --progress then wears it
# with theme set; pages read offline first, then online; words from the
# catalog kept plain; the Themes room's Community themes section; and the
# logic in CatalogLogic.js run under node. The QML itself is drawn only
# by a real Quickshell session (tests/menu_perf_test.sh).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY'
import json, os, re, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1; print("ok   " + name)
    else:
        failed += 1; print("FAIL " + name)

try:
    acts = json.loads(rd("system/usr/share/simurvan/actions.json"))["actions"]
except (ValueError, KeyError):
    acts = []
a = next((x for x in acts if x.get("id") == "menu:catalog"), {})
view = rd("shell/launcher/catalog/CatalogView.qml")
section = rd("shell/launcher/catalog/section.json")
svc = rd("shell/services/Catalog.qml")
logic = rd("shell/services/CatalogLogic.js")
la = rd("shell/launcher/Launcher.qml")
room = rd("shell/launcher/appearance/ThemeRoom.qml")
adr = rd("docs/adr/0420-community-themes-imported.md")

# The entry.
ok("More themes is a Style entry that opens the catalog page",
   a.get("title") == "More themes" and a.get("group") == "style" and a.get("do") == "shell:menu catalog")
ok("it is found by community, catalog, gallery, download and theme",
   all(w in a.get("words", "") for w in ["community", "catalog", "gallery", "download", "theme"]))
ids = [x.get("id") for x in acts if x.get("group") == "style"]
ok("it sits right after Themes", "shell:themes" in ids and ids.index("menu:catalog") == ids.index("shell:themes") + 1)

# The page and its card.
ok("section.json names the page", '"entry": "CatalogView.qml"' in section and '"name": "catalog"' in section)
ok("the launcher imports the page's folder", "import qs.launcher.catalog" in la)
ok("a card of its own, about 75 % of the screen, clamped",
   "id: catalogCard" in la
   and "width: Math.max(Math.min(980, win.width - 64), Math.min(Math.round(win.width * 0.75), 1760))" in la
   and "height: Math.max(Math.min(600, win.height - 96), Math.min(Math.round(win.height * 0.75), 1100))" in la)
ok("the menu's own card keeps its size and hides while the catalog shows",
   "width: Math.min(Ui.menuAlone ? 876 : 980, win.width - 64)" in la
   and "visible: win.open && Ui.menuPage !== \"catalog\"" in la
   and "visible: win.open && Ui.menuPage === \"catalog\"" in la)
ok("the card loads the page on this screen, Back through closePage",
   'active: Ui.menuPage === "catalog" && win.onThisScreen' in la
   and re.search(r"CatalogView \{\s*focus: true\s*avail: catalogView\.height\s*onBack: win\.closePage\(\)", la) is not None)
ok("the page takes the keys like the others", 'Ui.menuPage === "catalog" ? catalogView.item' in la)

# The grid and the chosen theme.
ok("a grid of cards: 480 px preview, name, author", "GridView {" in view and "sourceSize.width: 480" in view
   and "cell.modelData.title" in view and "cell.modelData.artist" in view)
ok("a card's colours come from the palette, drawn under its picture",
   "Logic.strip(cell.modelData.colors)" in view and "visible: status === Image.Ready" in view)
ok("pictures load off the render thread and are kept", "asynchronous: true" in view and "cache: true" in view and "reuseItems: true" in view)
ok("the chosen theme: 1200 px preview, badge, size, licence, repository, source line",
   "sourceSize.width: 1200" in view and "Logic.badgeText(root.cur.badge)" in view
   and "Logic.sizeText(root.cur.megabytes)" in view and "root.cur.license_shown" in view
   and "Qt.openUrlExternally(root.cur.repo)" in view and "root.cur.source" in view)
ok("words from the catalog stay plain text (no rich text in the page)",
   "StyledText" not in view and "RichText" not in view and "<a " not in view)
ok("search by name, artist, colour or tag; Tab through All, Dark, Light; Ctrl+S sorts",
   "Search by name, artist, colour or tag" in view and "Qt.Key_Tab" in view
   and "Logic.nextMode(" in view and "Qt.Key_S && (event.modifiers & Qt.ControlModifier)" in view
   and "Logic.nextSort(Catalog.sort)" in view)
ok("Enter installs and wears; Esc clears then closes; Backspace goes back",
   "root.wear()" in view and "Qt.Key_Return" in view and "Ui.launcherOpen = false" in view
   and 'k === Qt.Key_Backspace && field.text === ""' in view)
ok("the next page comes near the end, never all at once",
   "Logic.wantsMore(" in view and "Catalog.more()" in view and "var PAGE = 60;" in logic)
ok("the foot says offline, unreachable and nothing found",
   "Catalog.stale" in view and "Catalog.unreachable" in view and "No theme answers" in view)
ok("no numeric radius (ADR 0185)", not re.search(r"radius:\s*[0-9]", view))

# The service.
ok("the service reads the backend, offline first then online with previews",
   'Logic.args(root.query, root.mode, root.sort, offset, true)' in svc
   and 'Logic.args(root.query, root.mode, root.sort, lister.offset, false)' in svc)
ok("a stale answer (the ask changed meanwhile) is dropped", 'lister.want !== [root.query, root.mode, root.sort].join("\\u0001")' in svc)
ok("install with --progress, then wear with theme set",
   '["simurvan", "theme", "install", slug, "--progress"]' in logic and '["simurvan", "theme", "set", name]' in svc
   and "Logic.wearCommand(slug, installed)" in svc
   and "Logic.progressOf(line)" in svc and "Logic.installedName(said.text)" in svc)
ok("the large preview through theme catalog --preview", '["simurvan", "theme", "catalog", "--preview", slug]' in svc)
ok("one install at a time", "if (!slug || installer.running || setter.running)" in svc)
# Greptile on #520.
ok("an installed theme is worn as it is, never installed again",
   'Catalog.install(root.cur.slug, root.cur.installed || "")' in view
   and 'if (cmd[2] === "set") {' in svc and "setter.command = cmd;" in svc)
ok("the page opens with the words it was left with",
   re.search(r'Component\.onCompleted: \{\s*if \(Catalog\.query !== ""\)\s*field\.text = Catalog\.query;\s*Catalog\.open\(\);', view) is not None)
ok("a preview asked mid-download is fetched after it",
   "root.wantPreview = slug" in svc
   and "Qt.callLater(() => root.preview(root.wantPreview))" in svc)
ok("only a fetched preview is kept, so a failed one is asked again",
   'm[previewer.slug] = p.startsWith("/") ? p : ""' not in svc
   and "root.previews = Logic.withPreview(root.previews, previewer.slug, text.trim());" in svc)
# Greptile on #520, second review.
fetch_fn = re.search(r"function fetch\(offset\) \{(.*?)\n    \}", svc, re.S)
ok("a search while a page is read waits for it, never overwrites the page being read",
   fetch_fn is not None and re.match(r"\s*(//[^\n]*\s*if \(offset === 0\)\s*root\.wantMore = false;\s*)?if \(lister\.running\) \{\s*root\.queued = offset;\s*return;\s*\}", fetch_fn.group(1)) is not None
   and re.search(r"if \(root\.queued >= 0\) \{\s*const next = root\.queued;\s*root\.queued = -1;\s*root\.fetch\(next\);", svc) is not None)
ok("a theme's preview is read by its own name only (constructor, __proto__)",
   "Logic.previewOf(Catalog.previews, root.cur.slug)" in view and "Catalog.previews[" not in view
   and 'Logic.previewOf(root.previews, slug) !== ""' in svc and "root.previews[" not in svc)
ok("opening the page again shows the saved cards and reads them again",
   re.search(r"function open\(\) \{\s*if \(!settle\.running\)\s*root\.fetch\(0\);\s*\}", svc) is not None)
ctrl_guard = "if ((event.modifiers & Qt.ControlModifier) && (k === Qt.Key_Tab || k === Qt.Key_Backtab || (k >= Qt.Key_1 && k <= Qt.Key_9)))"
ok("Ctrl+Tab and Ctrl+1 to Ctrl+4 reach the menu's tabs from More themes",
   ctrl_guard in view and view.index(ctrl_guard) < view.index("else if (k === Qt.Key_Tab || k === Qt.Key_Backtab) {")
   and la.count("win.pageTabKey(event)") == 2 and "function pageTabKey(event) {" in la
   and re.search(r"id: catalogCard.*?Keys\.onPressed: event => \{\s*Ui\.key\(event\);\s*win\.pageTabKey\(event\);", la, re.S) is not None)
ok("the large preview gives way to the details on a short screen",
   "side.height - details.height - details.anchors.topMargin" in view and "id: details" in view)

# The Themes room.
ok("the Themes room says Community themes under a community theme's name",
   'nameOf: t => (t.display_name || t.name) + (t.community ? " \\u00b7 " + t.community.section : "")' in room)
ok("the ADR records the page", "shell/launcher/catalog/" in adr and "services/Catalog.qml" in adr)

# Greptile on #520, third review.
ok("the wear button gives the search field its keys back, so typing still searches",
   re.search(r"onClicked: \{\s*root\.wear\(\);\s*root\.focusField\(\);\s*\}", view) is not None)
more_fn = re.search(r"function more\(\) \{(.*?)\n    \}", svc, re.S)
ok("the next page asked while a page is read is asked once that one is done",
   more_fn is not None and re.search(r"if \(lister\.running\) \{\s*root\.wantMore = true;\s*return;\s*\}", more_fn.group(1)) is not None
   and re.search(r"root\.loading = false;.*?if \(root\.wantMore\) \{\s*root\.wantMore = false;\s*root\.more\(\);\s*\}", svc, re.S) is not None
   and "if (offset === 0)\n            root.wantMore = false;" in svc)
print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
py=$?

command -v node >/dev/null || { echo "missing: node"; exit 1; }
node - "$ROOT/shell/services/CatalogLogic.js" <<'JS'
const fs = require("fs"), vm = require("vm");
let fails = 0, passed = 0;
const ok = (name, cond) => { console.log((cond ? "ok   " : "FAIL ") + name); if (cond) passed++; else fails++; };
let src = "";
try { src = fs.readFileSync(process.argv[2], "utf8"); } catch (e) { ok("CatalogLogic.js is there", false); }
const ctx = {};
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\nthis.L = { PAGE, modes, sorts, nextMode, nextSort, labelOf, args, page, merged, wearCommand, progressOf, installedName, sizeText, badgeText, strip, columns, move, wantsMore, stateText, previewOf, withPreview };", ctx); }
catch (e) { ok("CatalogLogic.js loads: " + e, false); }
const L = ctx.L;
if (L) {
    const j = x => JSON.stringify(x);
    ok("Tab goes All, Dark, Light and round; Shift+Tab back", L.nextMode("", 1) === "dark" && L.nextMode("dark", 1) === "light" && L.nextMode("light", 1) === "" && L.nextMode("", -1) === "light");
    ok("the sort goes stars, newest, name and round", L.nextSort("stars") === "newest" && L.nextSort("newest") === "name" && L.nextSort("name") === "stars");
    ok("the sorts are named as people read them", L.labelOf(L.sorts, "stars") === "Most stars" && L.labelOf(L.sorts, "newest") === "Newest");
    ok("offline asks the disk only", j(L.args("", "", "stars", 0, true)) === j(["simurvan", "theme", "catalog", "--json", "--sort", "stars", "--offset", "0", "--limit", "60", "--offline"]));
    ok("online asks for the page's previews, with the words and the mode", j(L.args(" warm red ", "light", "name", 60, false)) === j(["simurvan", "theme", "catalog", "--json", "--sort", "name", "--offset", "60", "--limit", "60", "--query", "warm red", "--mode", "light", "--previews"]));
    ok("a mode that is not one is not passed", L.args("", "--evil", "stars", 0, true).indexOf("--evil") < 0);
    ok("a page reads; anything else is null", L.page('{"total":2,"entries":[{"slug":"a"}]}').total === 2 && L.page("nope") === null && L.page('{"entries":3}') === null);
    const a = [{ slug: "a" }, { slug: "b" }];
    ok("the first page stands alone", j(L.merged(a, { entries: [{ slug: "c" }] }, 0)) === j([{ slug: "c" }]));
    ok("a later page is added once, never twice", j(L.merged(a, { entries: [{ slug: "b" }, { slug: "c" }] }, 2).map(e => e.slug)) === j(["a", "b", "c"]));
    ok("the same page again (online after offline) replaces it", j(L.merged([{ slug: "a" }, { slug: "x" }], { entries: [{ slug: "y" }] }, 1).map(e => e.slug)) === j(["a", "y"]));
    ok("a slug named like an object's own property is a theme like any other (Greptile on #520)",
       j(L.merged([], { entries: [{ slug: "constructor" }, { slug: "__proto__" }, { slug: "toString" }, { slug: "constructor" }] }, 0).map(e => e.slug)) === j(["constructor", "__proto__", "toString"]));
    ok("Enter wears an installed theme as it is and installs any other (Greptile on #520)",
       j(L.wearCommand("nord", "nord-imported")) === j(["simurvan", "theme", "set", "nord-imported"])
       && j(L.wearCommand("nord", "")) === j(["simurvan", "theme", "install", "nord", "--progress"])
       && j(L.wearCommand("nord", null)) === j(["simurvan", "theme", "install", "nord", "--progress"]));
    ok("progress lines are a share of one", L.progressOf("progress 50 200") === 0.25 && L.progressOf("progress 9 0") === 0 && L.progressOf("progress 300 200") === 1 && L.progressOf("note: x") === -1);
    ok("the installed name is the first theme's", L.installedName("installed sunset-imported by someone (MIT); reads\ninstalled sunset-imported-light by someone") === "sunset-imported" && L.installedName("error: x") === "");
    ok("size in MB", L.sizeText(12) === "12 MB" && L.sizeText(0.4) === "Under 1 MB" && L.sizeText(0) === "" && L.sizeText(undefined) === "");
    ok("the badge in words", L.badgeText("readable") === "Readable" && L.badgeText("auto-fixed") === "Auto-fixed" && L.badgeText("warn") === "Warn" && L.badgeText(null) === "");
    ok("the strip takes only colours", j(L.strip({ base: "#101010", accent: "#ff0000", red: "red", text: null })) === j(["#101010", "#ff0000"]) && j(L.strip(null)) === "[]");
    ok("cards across: at least one", L.columns(1000, 250) === 4 && L.columns(100, 250) === 1);
    ok("the grid moves in two directions and stays in it", L.move(5, 10, 4, "up") === 1 && L.move(1, 10, 4, "up") === 1 && L.move(7, 10, 4, "down") === 9 && L.move(0, 10, 4, "left") === 0 && L.move(9, 10, 4, "right") === 9 && L.move(0, 0, 4, "down") === 0);
    ok("page keys move three rows", L.move(0, 40, 4, "pagedown") === 12 && L.move(13, 40, 4, "pageup") === 1);
    ok("the next page is asked within two rows of the end", L.wantsMore(52, 60, 200, 4) && !L.wantsMore(10, 60, 200, 4) && !L.wantsMore(59, 60, 60, 4));
    const none = {};
    const m1 = L.withPreview(none, "constructor", "/c.png");
    const m2 = L.withPreview(m1, "__proto__", "/p.png");
    ok("a preview is read by the theme's own name only (Greptile on #520)",
       L.previewOf({}, "constructor") === "" && L.previewOf({}, "__proto__") === "" && L.previewOf({}, "toString") === ""
       && L.previewOf(m2, "constructor") === "/c.png" && L.previewOf(m2, "__proto__") === "/p.png"
       && L.previewOf(m2, "toString") === "" && Object.keys(none).length === 0 && L.previewOf(null, "a") === "");
    ok("only a fetched path is kept as a preview", L.previewOf(L.withPreview({}, "a", "error: no"), "a") === "" && L.previewOf(L.withPreview({}, "a", ""), "a") === "");
    ok("the foot says the install", L.stateText("installing", 0.5, "") === "Installing 50%" && L.stateText("installing", -1, "") === "Installing" && L.stateText("done", 1, "nord") === "Worn: nord, in Themes under Community themes" && L.stateText("", 0, "") === "");
}
console.log(passed + " passed, " + fails + " failed");
process.exit(fails ? 1 : 0);
JS
js=$?
[ "$py" -eq 0 ] && [ "$js" -eq 0 ]
