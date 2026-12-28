#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks and the node script
# The menu's Emoji tab (ADR 0330): the search, the grid, moving in it, the
# skin tone and what was used lately (shell/services/EmojiLogic.js) run
# with node, and the service, the tab, SUPER+. and the packages checked to
# do what the record says. `simurvan emoji index` is tested by cargo
# (emoji.rs). Needs node; no display, no Quickshell.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
command -v node >/dev/null || { echo "missing: node"; exit 1; }
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
tally() {
    local line
    while IFS= read -r line; do
        case $line in
            "PASS "*) PASS=$((PASS + 1)) ;;
            *) FAIL=$((FAIL + 1)); printf '%s\n' "$line" ;;
        esac
    done
}

L=$ROOT/shell/services/EmojiLogic.js
S=$ROOT/shell/services/Emoji.qml
V=$ROOT/shell/launcher/emoji/EmojiView.qml
LA=$ROOT/shell/launcher/Launcher.qml

tally < <(node - "$L" <<'EOF'
const fs = require("fs"), vm = require("vm");
let src;
try { src = fs.readFileSync(process.argv[2], "utf8"); }
catch (e) { console.log("FAIL cannot read " + process.argv[2]); process.exit(0); }
const ctx = { console };
vm.createContext(ctx);
try { vm.runInContext(src.replace(/^\.pragma library\s*$/m, "") + "\nthis.RECENT = RECENT; this.FOUND = FOUND;", ctx); }
catch (e) { console.log("FAIL cannot load: " + e); process.exit(0); }
const ok = (name, cond) => console.log((cond ? "PASS " : "FAIL ") + name);
// A check that throws is one failed check, never a silent pass that skips
// the rest (review on #389).
try {
const { fold, prepare, search, shown, rows, step, firstCell, used, toFile, fromFile, title, RECENT } = ctx;

const index = {
    groups: [{ name: "Smileys & Emotion", icon: "😀" }, { name: "People & Body", icon: "👍" }, { name: "Animals & Nature", icon: "🐱" }],
    emoji: [
        { e: "😀", g: 0, n: "grinning face", k: ["face", "grin"] },
        { e: "😂", g: 0, n: "face with tears of joy", k: ["laugh", "خنده"] },
        { e: "👍", g: 1, n: "thumbs up", k: ["+1", "like"], v: ["👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"] },
        { e: "🐱", g: 2, n: "cat face", k: ["cat", "pet", "گربه", "Katze"] },
        { e: "🐈", g: 2, n: "cat", k: ["pet", "گربه"] },
        { e: "🐈‍⬛", g: 2, n: "black cat", k: ["گربه سیاه"] },
    ],
};
const items = prepare(index);

ok("letters folded as people type them: case, accents, Arabic and Persian forms", fold("Café") === "cafe" && fold("كتاب") === "کتاب" && fold("علي") === "علی" && fold("می\u200cخواهم") === "می خواهم" && fold("  a  b ") === "a b");
ok("prepared once: the words folded beside the words", items[3].kf.indexOf("katze") >= 0 && items[0].nf === "grinning face" && items[2].v.length === 5 && items[0].v === null);

const cats = search(items, "cat");
ok("a name found, the whole name first, then where a name starts", cats[0].item.e === "🐈" && cats[1].item.e === "🐱" && cats.map(x => x.item.e).indexOf("🐈‍⬛") > 0);
ok("found by a word in another language, and that word said", (() => { const r = search(items, "گربه"); return r.length === 3 && r[0].word === "گربه" && r.every(x => x.word !== ""); })());
ok("a word typed with the Arabic yeh or kaf finds the Persian", search(items, "گربه سياه").length === 1 && search(items, "گربه سياه")[0].item.e === "🐈‍⬛");
ok("found by a keyword, case and accents aside", search(items, "KATZE")[0].item.e === "🐱" && search(items, "katzé")[0].item.e === "🐱");
ok("a name's own match says no extra word", search(items, "thumbs")[0].word === "");
ok("two letters match only from a word's start", search(items, "at").length === 0 && search(items, "gr").map(x => x.item.e).join() === "😀");
ok("nothing typed finds nothing; the limit holds", search(items, "  ").length === 0 && search(items, "c", 1).length === 1);

ok("the skin tone shown where an emoji has tones", shown(items[2], 0) === "👍" && shown(items[2], 3) === "👍🏽" && shown(items[0], 3) === "😀" && shown(null, 1) === "");

const r = rows(items, index.groups, ["🐱", "gone", "👍"], "", 4);
ok("used lately first (what is no longer there left out), then each group with its head", r.rows[0].head === "Used lately" && r.rows[1].cells.map(c => c.item.e).join() === "🐱,👍" && r.rows[2].head === "Smileys & Emotion" && r.starts.recent === 0 && r.starts[0] === 2 && r.starts[2] === 6);
ok("rows of the columns given", rows(items, index.groups, [], "", 1).rows.filter(x => x.cells).length === 6 && r.rows[7].cells.length === 3);
ok("nothing used lately, no head for it", rows(items, index.groups, [], "", 4).rows[0].head === "Smileys & Emotion");
const f = rows(items, index.groups, [], "cat", 2);
ok("searching: one part of what was found, best first", f.found === 3 && f.rows[0].head === "3 found" && f.rows[1].cells[0].item.e === "🐈" && f.rows.length === 3);
ok("searching for nothing found: no rows", rows(items, index.groups, [], "zzzz", 4).rows.length === 0 && rows(items, index.groups, [], "zzzz", 4).found === 0);

const g = rows(items, index.groups, [], "", 2).rows;  // head, [😀😂], head, [👍], head, [🐱🐈], [🐈‍⬛]
ok("the first cell is past a head", JSON.stringify(firstCell(g, 0, 1)) === '{"row":1,"col":0}' && firstCell([], 0, 1) === null);
ok("right at a row's end goes on to the next row's first, past a head", JSON.stringify(step(g, { row: 1, col: 1 }, 1, 0)) === '{"row":3,"col":0}');
ok("left at a row's start goes back to the row before's last", JSON.stringify(step(g, { row: 5, col: 0 }, -1, 0)) === '{"row":3,"col":0}');
ok("down keeps the column as far as the row reaches", JSON.stringify(step(g, { row: 1, col: 1 }, 0, 1)) === '{"row":3,"col":0}' && JSON.stringify(step(g, { row: 5, col: 1 }, 0, 1)) === '{"row":6,"col":0}');
ok("at the ends it stays", JSON.stringify(step(g, { row: 1, col: 0 }, -1, 0)) === '{"row":1,"col":0}' && JSON.stringify(step(g, { row: 6, col: 0 }, 0, 8)) === '{"row":6,"col":0}');
ok("no cell chosen: the first", JSON.stringify(step(g, null, 0, 1)) === '{"row":1,"col":0}');

let u = [];
for (let i = 0; i < RECENT + 5; i++) u = used(u, "e" + i);
ok("used lately: newest first, once each, at most 24", used(["a", "b", "c"], "b").join() === "b,a,c" && u.length === RECENT && u[0] === "e28");
ok("the state file, and a bad one read as nothing", fromFile(toFile(["😀"], 3)).tone === 3 && fromFile(toFile(["😀"], 3)).recent.join() === "😀" && fromFile("nope").tone === 0 && fromFile('{"tone": 9, "recent": [1, "x"]}').tone === 0 && fromFile('{"tone": 9, "recent": [1, "x"]}').recent.join() === "x");
ok("each group by the emoji people know it by, a new group by its own", ctx.groupIcon({ name: "Objects", icon: "👓" }) === "💡" && ctx.groupIcon({ name: "New", icon: "🆕" }) === "🆕" && ctx.groupIcon(null) === "");
ok("a name in sentence case", title("thumbs up") === "Thumbs up" && title("") === "");

// Review on #389.
ok("the Persian heh with yeh above is heh, even taken apart", fold("\u06af\u0631\u0628\u06c0") === fold("\u06af\u0631\u0628\u0647") && search(items, "\u06af\u0631\u0628\u06c0 \u0633\u06cc\u0627\u0647").length === 1 && search(items, "\u06af\u0631\u0628\u06c0 \u0633\u06cc\u0627\u0647")[0].item.e === "🐈‍⬛");
const faces = search(items, "face").map(x => x.item.e);
ok("a name that starts with the words before a keyword that is them", faces[0] === "😂" && faces.indexOf("😂") < faces.indexOf("😀"));
ok("the whole name, its start, a whole keyword, a keyword's start, in that order", (() => {
    const t = prepare({ emoji: [
        { e: "a", g: 0, n: "x other", k: ["zebra"] },
        { e: "b", g: 0, n: "x other", k: ["zeb"] },
        { e: "c", g: 0, n: "zeb thing", k: [] },
        { e: "d", g: 0, n: "zeb", k: [] },
    ] });
    return search(t, "zeb").map(x => x.item.e).join() === "d,c,b,a";
})());
const before = rows(items, index.groups, [], "", 2).rows;   // head, [😀😂], head, [👍], head, [🐱🐈], [🐈‍⬛]
const after = rows(items, index.groups, ["🐱"], "", 2).rows; // head, [🐱], head, [😀😂], head, [👍], head, [🐱🐈], [🐈‍⬛]
ok("the chosen emoji found again in the new rows, the one nearest where it was", JSON.stringify(ctx.keep(after, items[3], 5)) === '{"row":7,"col":0}' && JSON.stringify(ctx.keep(after, items[3], 1)) === '{"row":1,"col":0}' && JSON.stringify(ctx.keep(before, items[1], 1)) === '{"row":1,"col":1}');
ok("an emoji no longer there, or none chosen: not found", ctx.keep(before, { e: "zz" }, 1) === null && ctx.keep(before, null, 1) === null);
ok("the layouts a read is for, one string for the same layouts", ctx.layoutKey([{ layout: "us" }, { layout: "ir", variant: "pes" }]) === "us,ir" && ctx.layoutKey([]) === "" && ctx.layoutKey(null) === "" && JSON.stringify(ctx.layoutArgs([{ layout: "us" }, null, { layout: "ir" }])) === '["--layout","us","--layout","ir"]');
ok("layouts changed: read again now, after the read running, or not at all", ctx.onLayouts("us", "us", false, true) === "" && ctx.onLayouts("us", "us,ir", true, true) === "after" && ctx.onLayouts("us", "us,ir", false, true) === "now" && ctx.onLayouts("", "us,ir", false, false) === "");
ok("changes made before the file was read, kept on top of it", (() => {
    const s = ctx.replay(fromFile(toFile(["😀", "👍"], 2)), [{ use: "👍" }, { tone: 4 }, { use: "🐱" }]);
    return s.recent.join() === "🐱,👍,😀" && s.tone === 4 && ctx.replay(fromFile(""), []).recent.length === 0;
})());
} catch (e) { console.log("FAIL threw: " + e); }
EOF
)

# The service.
check "read once from simurvan emoji index, with the keyboard layouts" bash -c 'grep -qF "reader.command = [\"simurvan\", \"emoji\", \"index\"].concat(Logic.layoutArgs(Keyboard.layouts));" "$1" && grep -qF "[\"--layout\", l.layout]" "$2" && grep -qF "if (root.status === \"\" && !reader.running)" "$1"' _ "$S" "$L"
check "read again when the layouts change, only when they did, once a read running ends" bash -c 'grep -A3 -F "function onLayoutsChanged()" "$1" | grep -qF "Logic.onLayouts(root.readFor, Logic.layoutKey(Keyboard.layouts), reader.running, root.wanted)" && grep -qF "root.again = true;" "$1" && grep -A6 -F "onExited: {" "$1" | grep -qF "root.read();"' _ "$S"
check "a read for layouts no longer chosen is left unused" bash -c 'grep -A2 -F "onStreamFinished: {" "$1" | grep -qF "if (root.readFor !== Logic.layoutKey(Keyboard.layouts))"' _ "$S"
check "used or a tone chosen before the file is read: kept on top of it, then saved" bash -c 'grep -qF "onLoaded: root.restore(text())" "$1" && grep -qF "onLoadFailed: root.restore(\"\")" "$1" && grep -qF "Logic.replay(Logic.fromFile(text), root.queued)" "$1" && sed -n "/function change(c)/,/^    }/p" "$1" | grep -qF "if (root.restored)"' _ "$S"
check "without the unicode-emoji package it says so" bash -c 'grep -qF "root.status = \"missing\";" "$1" && grep -qF "The emoji list is not installed (unicode-emoji)" "$2"' _ "$S" "$V"
check "typed with wtype once the menu let go, never through the clipboard" bash -c 'grep -qF "Quickshell.execDetached([\"wtype\", \"--\", typer.text])" "$1" && sed -n "/function type(it)/,/^    }/p" "$1" | grep -qF "Ui.launcherOpen = false;" && ! sed -n "/function type(it)/,/^    }/p" "$1" | grep -qF "Clipboard"' _ "$S"
check "copied through the clipboard service" bash -c 'sed -n "/function copy(it)/,/^    }/p" "$1" | grep -qF "Clipboard.copy({"' _ "$S"
check "the tone and what was used lately kept, atomically, in emoji.json" bash -c 'grep -qF "/simurvan/emoji.json" "$1" && grep -qF "atomicWrites: true" "$1" && grep -qF "Logic.toFile(root.recent, root.tone)" "$1"' _ "$S"

# The tab.
# ADR 0342: Emoji is a picker after Clipboard, no longer a tab of the strip.
check "Emoji is the picker after Clipboard, its page of the card, no tab (ADR 0342)" bash -c '! grep -qF "{ id: \"emoji\", title: \"Emoji\"" "$1" && grep -qF "var pickers = [\"clipboard\", \"emoji\", \"symbols\"];" "$1" && grep -qF "sourceComponent: EmojiView {" "$2"' _ "$ROOT/shell/services/MenuText.js" "$LA"
check "SUPER+. opens it" bash -c 'python3 -c "
import json, sys
a = [x for x in json.load(open(sys.argv[1]))[\"actions\"] if x[\"id\"] == \"menu:emoji\"][0]
assert a[\"key\"] == [\"SUPER\", \".\"] and a[\"bind\"] == \"period\" and a[\"do\"] == \"shell:menu emoji\"
" "$1" && grep -qF "| \`SUPER+.\` | \`menu:emoji\` |" "$2"' _ "$ROOT/system/usr/share/simurvan/actions.json" "$ROOT/docs/KEYBINDINGS.md"
check "the page reads the index the first time it opens" grep -qF "Component.onCompleted: Emoji.ensure()" "$V"
check "Enter types, Shift+Enter copies, Ctrl+1–6 the tone, Ctrl+←→ the group" bash -c 'grep -qF "Emoji.copy(root.cur.item);" "$1" && grep -qF "Emoji.type(root.cur.item);" "$1" && grep -qF "Emoji.setTone(event.key - Qt.Key_1);" "$1" && grep -qF "root.stepGroup(-1);" "$1"' _ "$V"
check "the arrows move in the grid only where the search has no words to move in, nor a selection, nor Shift" bash -c 'grep -qF "event.key === Qt.Key_Left && field.input.cursorPosition === 0 && !shift && field.input.selectedText === \"\"" "$1" && grep -qF "event.key === Qt.Key_Right && field.input.cursorPosition === field.text.length && !shift && field.input.selectedText === \"\"" "$1"' _ "$V"
check "a copy keeps the emoji chosen and the place; new words or a new list start at the top" bash -c 'b=$(sed -n "/onRowsChanged: {/,/^    }/p" "$1"); grep -qF "const same = root.words === root.seenWords && Emoji.items === root.seenItems;" <<<"$b" && grep -qF "const kept = same ? Logic.keep(root.rows, root.chosen, root.at ? root.at.row : 0) : null;" <<<"$b" && grep -qF "list.contentY = y;" <<<"$b" && grep -qF "list.positionViewAtBeginning();" <<<"$b" && grep -qF "onAtChanged: root.chosen = root.cur ? root.cur.item : null" "$1"' _ "$V"
check "quiet: one tone dot until it is opened, groups faint until in view" bash -c 'grep -qF "model: root.tones ? [0, 1, 2, 3, 4, 5] : [Emoji.tone]" "$1" && grep -qF "opacity: tab.on || (tabMouse.containsMouse && !Ui.keysShown) ? 1 : 0.45" "$1"' _ "$V"
check "the line says the word it was found by, isolated so a right-to-left word sits in its quotes" grep -qF 'root.cur.word !== "" ? "\u201c\u2068" + root.cur.word + "\u2069\u201d"' "$V"
check "a key that reaches the page works, typing goes back to the search" bash -c 'grep -qF "    Keys.onPressed: event => {" "$1" && grep -qF "field.input.insert(field.input.cursorPosition, event.text);" "$1"' _ "$V"
check "motion only with motion allowed" bash -c '[[ $(grep -c "enabled: !Theme.reducedMotion" "$1") -ge 2 ]]' _ "$V"
check "English only on the page" bash -c '! grep -nP "[\x{0600}-\x{06FF}]" "$1" "$2"' _ "$V" "$S"

# The data is the system's.
check "the emoji list, the words and wtype are installed (BASE_TOOLS, until the aarch64 lock carries them)" bash -c 'for p in unicode-emoji unicode-cldr-annotations wtype; do sed -n "/^pub const BASE_TOOLS/,/^];/p" "$1" | grep -qF "    \"$p\"," || exit 1; done' _ "$ROOT/crates/simurvan-system/src/baseline.rs"
check "wtype is a program the system runs" bash -c 'grep -qP "^wtype\twtype\twtype$" "$1"' _ "$ROOT/packaging/programs.tsv"
check "the record and the index" bash -c 'grep -qF "| [0330](0330-" "$1" && grep -qF "ADR 0330" "$2"' _ "$ROOT/docs/adr/README.md" "$ROOT/CHANGELOG.md"

printf 'shell emoji: %d passed, %d failed\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]]
