#!/usr/bin/env bash
# simurvan:lane arch
# The menu finds it in every language (ADR 0303).
#
# `simurvan menu keys` builds the search keys from the fixture apps
# (tests/fixtures/menu-search/applications, names in many languages) and
# the system's xkeyboard-config; then, with node and shell/services/
# MenuText.js as the menu runs it:
#
#  1. every line of tests/fixtures/menu-search/corpus.tsv (what is typed,
#     the item that must come first, and the user's own layouts when the
#     line needs them) finds that item first: 12 scripts, names in other
#     languages, Latin letters, sound, and text typed on the Persian,
#     Arabic, Russian, Ukrainian, Greek, Hebrew and Thai keys;
#  2. Rust and JavaScript fold every name of every fixture app alike (the
#     rule is written in both; ADR 0303), every Unicode decimal digit
#     folds to its ASCII digit, and both hold the same digit runs;
#  3. the search keeps its budget with the keys in: the 95th percentile of
#     one key over a 500-entry index, typed letter by letter, is under 4 ms.
#
#   tests/menu_search_test.sh [SIMURVAN_BINARY]
#
# Needs node and /usr/share/X11/xkb/symbols (xkeyboard-config); SIMURVAN_XKB
# points elsewhere.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BIN=${1:-$ROOT/target/debug/simurvan}
XKB=${SIMURVAN_XKB:-/usr/share/X11/xkb/symbols}
FIX=$ROOT/tests/fixtures/menu-search
command -v node >/dev/null || { echo "missing: node"; exit 1; }
[[ -x $BIN ]] || { echo "missing: $BIN (cargo build -p simurvan-cli)"; exit 1; }
[[ -d $XKB ]] || { echo "missing: $XKB (xkeyboard-config)"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if ! "$BIN" menu keys --data-dir "$FIX" --xkb "$XKB" --out "$work/keys.json"; then
    echo "FAIL simurvan menu keys"
    exit 1
fi

node - "$ROOT/shell/services/MenuText.js" "$work/keys.json" "$FIX" <<'EOF'
const fs = require("fs"), vm = require("vm"), path = require("path");
const [js, keysFile, fix] = process.argv.slice(2);
const ctx = {};
vm.createContext(ctx);
vm.runInContext(fs.readFileSync(js, "utf8").replace(/^\.pragma library\s*$/m, ""), ctx);
const { fold, foldMap, indexed, rank, skeleton } = ctx;
const keys = JSON.parse(fs.readFileSync(keysFile, "utf8"));
let pass = 0, fail = 0;
const ok = (name, cond, more) => {
    if (cond) pass++;
    else { fail++; console.log("FAIL " + name + (more ? " (" + more + ")" : "")); }
};

// The items as the menu makes them: an app's title is its Name, its
// words its GenericName and Keywords; and a few of the shell's own.
const dir = path.join(fix, "applications");
const apps = {};
const items = [];
for (const f of fs.readdirSync(dir).sort()) {
    const text = fs.readFileSync(path.join(dir, f), "utf8");
    const id = f.replace(/\.desktop$/, "");
    const names = [];
    let title = "", words = [];
    for (const line of text.split("\n")) {
        const m = /^(Name|GenericName|Keywords|X-GNOME-FullName)(\[[^\]]+\])?=(.*)$/.exec(line.trim());
        if (!m) continue;
        const vals = m[1] === "Keywords" ? m[3].split(";").filter(x => x.trim() !== "") : [m[3]];
        names.push(...vals);
        if (m[1] === "Name" && !m[2]) title = m[3];
        if (!m[2] && m[1] !== "Name") words.push(...vals);
    }
    apps[id] = names;
    items.push({ id: "app:" + id, title: title, words: words.join(" ").toLowerCase() });
}
items.push({ id: "panel:wifi", title: "Wi-Fi", words: "wireless network internet" });
items.push({ id: "panel:sound", title: "Sound", words: "volume audio speaker" });
items.push({ id: "panel:display", title: "Display", words: "screen brightness night light" });
items.push({ id: "panel:bluetooth", title: "Bluetooth", words: "devices headphones" });
items.push({ id: "panel:battery", title: "Battery", words: "power charge" });
const index = indexed(items, keys.apps);

// 1. The corpus.
const lines = fs.readFileSync(path.join(fix, "corpus.tsv"), "utf8").split("\n");
let count = 0;
const scripts = new Set();
for (const line of lines) {
    if (line.trim() === "" || line.startsWith("#")) continue;
    const [typed, want, mine, script] = line.split("\t");
    const lang = { layouts: keys.layouts, latin: keys.latin, mine: mine ? mine.split(",").filter(x => x) : [], why: {} };
    const got = rank(index, typed, {}, 1e9, 5, lang);
    count++;
    if (script) scripts.add(script);
    ok("\"" + typed + "\" finds " + want + " first", got.length > 0 && got[0].id === want,
        "got " + got.map(x => x.id).join(", "));
}
ok("the corpus covers at least 12 scripts", scripts.size >= 12, scripts.size + ": " + [...scripts].join(" "));
for (const l of ["ir", "ara", "ru", "ua", "gr", "il", "th"])
    ok("the keys file reads the " + l + " layout", keys.layouts[l] !== undefined && Object.keys(keys.layouts[l]).length >= 20);

// 2. Rust and JavaScript fold alike.
for (const id in apps) {
    const n = (keys.apps[id] || {}).n || [];
    for (const name of apps[id])
        ok("fold agrees on " + JSON.stringify(name), n.indexOf(fold(name)) >= 0, "js " + JSON.stringify(fold(name)));
}
// The sound is one rule too: JavaScript's skeleton of each Latin reading
// the binary wrote is the sound the binary wrote beside it.
for (const id in keys.apps) {
    const e = keys.apps[id];
    for (const l of e.l || [])
        ok("the sound of " + JSON.stringify(l) + " agrees", (e.s || []).indexOf(skeleton(l)) >= 0, "js " + JSON.stringify(skeleton(l)) + " rust " + JSON.stringify(e.s));
}
// The highlight map folds as search does, so a match is always lit.
for (const id in apps)
    for (const name of apps[id])
        ok("the highlight map folds " + JSON.stringify(name) + " as search does", foldMap(name).s === fold(name), JSON.stringify(foldMap(name).s));

// Every decimal digit of every script (Unicode category Nd, as this node
// knows it) folds to its ASCII digit, by whole code points; and Rust's
// table of digit runs is JavaScript's, so both fold every digit alike.
{
    let missed = [];
    for (let c = 0x80; c < 0x110000; c++) {
        const ch = String.fromCodePoint(c);
        if (!/\p{Nd}/u.test(ch)) continue;
        const want = /^[0-9]$/.test(ch.normalize("NFKD")) ? ch.normalize("NFKD") : null;
        const got = fold(ch);
        if (!/^[0-9]$/.test(got) || (want !== null && got !== want)) missed.push("U+" + c.toString(16).toUpperCase());
    }
    ok("every Unicode decimal digit folds to an ASCII digit", missed.length === 0, missed.slice(0, 8).join(" "));
    const table = src => (src.match(/0x[0-9A-F]{4,5}/g) || []).map(x => parseInt(x, 16));
    const jsSrc = fs.readFileSync(js, "utf8");
    const rsSrc = fs.readFileSync(path.join(path.dirname(js), "..", "..", "crates", "simurvan-cli", "src", "menu_keys.rs"), "utf8");
    const jsT = table(jsSrc.slice(jsSrc.indexOf("const digitZeros"), jsSrc.indexOf("];", jsSrc.indexOf("const digitZeros"))));
    const rsT = table(rsSrc.slice(rsSrc.indexOf("const DIGIT_ZEROS"), rsSrc.indexOf("];", rsSrc.indexOf("const DIGIT_ZEROS"))));
    ok("Rust and JavaScript hold the same digit runs", jsT.length > 60 && JSON.stringify(jsT) === JSON.stringify(rsT), jsT.length + " vs " + rsT.length);
    for (const z of jsT)
        ok("the run at U+" + z.toString(16).toUpperCase() + " is ten digits from zero to nine", fold(String.fromCodePoint(z)) === "0" && fold(String.fromCodePoint(z + 9)) === "9");
}

// 3. The budget: 500 entries with every key, typed letter by letter.
const big = [];
const bigKeys = {};
for (let k = 0; big.length < 500; k++) {
    const it = items[k % items.length];
    const id = it.id + "-" + k;
    big.push({ id: id, title: it.title + (k >= items.length ? " " + k : ""), words: it.words });
    if (it.id.startsWith("app:")) bigKeys[id.slice(4)] = keys.apps[it.id.slice(4)];
}
const bigIndex = indexed(big, bigKeys);
const queries = ["firefox", "فایرفاکس", "بهقثبخط", "терминал", "αρχεια", "faierfox", "jgdvhl", "calc", "ファイル", "wifi"];
const times = [];
const lang = { layouts: keys.layouts, latin: keys.latin, mine: ["us", "ir"] };
for (let round = 0; round < 20; round++)
    for (const q of queries)
        for (let i = 1; i <= [...q].length; i++) {
            const part = [...q].slice(0, i).join("");
            const t0 = process.hrtime.bigint();
            rank(bigIndex, part, {}, 1e9, 40, lang);
            times.push(Number(process.hrtime.bigint() - t0) / 1e6);
        }
times.sort((a, b) => a - b);
const p95 = times[Math.min(times.length - 1, Math.ceil(times.length * 0.95) - 1)];
ok("one key's search, 95th percentile, under 4 ms over 500 entries", p95 < 4, p95.toFixed(2) + " ms");
console.log("search p95 " + p95.toFixed(2) + " ms over " + times.length + " keys; " + count + " corpus lines");
console.log((fail === 0 ? "PASS" : "FAIL") + ": " + pass + " passed, " + fail + " failed");
process.exit(fail === 0 ? 0 : 1);
EOF
