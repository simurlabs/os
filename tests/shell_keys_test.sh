#!/usr/bin/env bash
# The Keys panel, made to be learnt (ADR 0229), read from the files; the
# pure part, shell/services/KeysLogic.js, run with node against the real
# actions.json: the keys it opens on, the groups as chips, a word search,
# a chord looked up, the order a chord is said in, and what Enter runs;
# and the keys inside the menu (ADR 0255): one list, MenuText.keys, that
# the Keys panel shows as its own group and docs/KEYBINDINGS.md writes
# out, with every key the menu answers on it.
set -uo pipefail
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
python3 - "$ROOT" <<'PY'
import json, os, re, subprocess, sys
root = sys.argv[1]
def rd(p):
    try:
        return open(os.path.join(root, p), encoding="utf-8").read()
    except OSError:
        return ""
fails = []
passed = [0]
def ok(name, cond):
    print(("ok   " if cond else "FAIL ") + name)
    if cond:
        passed[0] += 1
    else:
        fails.append(name)

kp = rd("shell/panels/keys/KeysPage.qml")
kl = rd("shell/services/KeysLogic.js")
kc = rd("shell/components/KeyChord.qml")
aq = rd("shell/services/Actions.qml")
lua = rd("system/usr/share/simurvan/hypr/keys.lua")
try:
    doc = json.loads(rd("system/usr/share/simurvan/actions.json"))
except ValueError:
    doc = {}
acts = doc.get("actions", [])
byid = {a["id"]: a for a in acts}

JS = r"""
const fs = require("fs"), vm = require("vm");
const out = {};
let src = "";
try { src = fs.readFileSync(process.argv[1], "utf8"); } catch (e) { console.log("{}"); process.exit(0); }
const doc = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
const A = doc.actions, G = doc.key_groups;
const c = {};
vm.createContext(c);
vm.runInContext(src.replace(/^\.pragma library\s*$/m, ""), c);
const t = (k, f) => { try { out[k] = f(); } catch (e) { out[k] = "error: " + e.message; } };
const ids = l => l.map(a => a.id);
const by = id => A.find(a => a.id === id);
t("ordered", () => c.ordered(["W", "shift", "ALT", "ctrl", "SUPER"]));
t("caps", () => c.caps(["SUPER", "CTRL", "Esc"]).map(x => [x.label, x.super]));
t("capsNames", () => [c.caps(["SUPER", "Return"])[1].label, c.caps(["SUPER", "Space"])[1].label, c.caps(["SUPER", "SHIFT", "S"]).map(x => x.label)]);
t("said", () => c.said(["CTRL", "SUPER", "W"]));
t("top", () => ids(c.top(A, doc.top_keys)));
t("topBad", () => ids(c.top(A, ["nope", "menu:keyboard", "app:terminal"])));
t("chips", () => c.chips(G).map(x => [x.digit, x.title, x.id]));
t("digit", () => [c.groupOfDigit(G, 0), c.groupOfDigit(G, 1), c.groupOfDigit(G, 4), c.groupOfDigit(G, 5), c.groupOfDigit(G, 9)]);
t("match", () => [c.matches(by("panel:wifi"), "WI"), c.matches(by("panel:wifi"), "ctrl w"), c.matches(by("app:terminal"), "enter"),
                  c.matches(by("panel:wifi"), "sound"), c.matches(by("panel:keys"), "slash"), c.matches(by("app:files"), "")]);
t("all", () => { const l = c.layout(A, G, "", ""); return [l.flat.length, l.left.filter(x => x.title).map(x => x.title), l.right.filter(x => x.title).map(x => x.title)]; });
t("allOrder", () => { const l = c.layout(A, G, "", ""); return ids(l.flat).slice(0, 2).concat(ids(l.flat).slice(-1)); });
t("window", () => { const l = c.layout(A, G, "window", ""); return [l.flat.length, l.left.length, l.right.length, l.left[0].title, l.right.some(x => x.title)]; });
t("small", () => { const l = c.layout(A, G, "tools", ""); return [l.left.length, l.right.length]; });
t("tallest", () => c.tallest(A, G));
t("place", () => { const l = c.layout(A, G, "", ""); return [l.left.slice(0, 3).map(e => [e.h, e.top]), l.right[0].top, l.left.every((e, i) => i === 0 || e.top === l.left[i - 1].top + l.left[i - 1].h + 2)]; });
t("near", () => { const r = { action: {}, h: 34, top: 1000 }; return [c.near(r, 0, 300), c.near(r, 600, 300), c.near(r, 800, 300), c.near(r, 1100, 300), c.near(r, 1160, 300), c.near({ h: 28, top: 0 }, 0, 0)]; });
t("search", () => ids(c.layout(A, G, "open", "wi-fi").flat).concat(ids(c.layout(A, G, "", "wifi").flat)));
t("searchKey", () => ids(c.layout(A, G, "", "ctrl w").flat));
t("searchNone", () => c.layout(A, G, "", "zzzz").flat.length);
t("chordCtrlW", () => c.chordOf(0x57, "\u0017", { ctrl: true }, true));
t("chordSuperZ", () => c.chordOf(0x5a, "z", { super: true }, false));
t("chordWait", () => [c.chordOf(0x45, "e", {}, true), c.chordOf(0x01000004, "\r", {}, true), c.chordOf(0x2f, "/", { shift: true }, true), c.chordOf(0x53, "S", { shift: true }, true)]);
t("chordMod", () => c.chordOf(0x01000021, "", { ctrl: true }, true));
t("isChord", () => [c.isChord({}, false), c.isChord({ shift: true }, false), c.isChord({ ctrl: true }, false), c.isChord({ alt: true }, false), c.isChord({ super: true }, false), c.isChord({}, true)]);
t("find", () => [c.find(A, ["SUPER", "CTRL", "W"]), c.find(A, ["CTRL", "SUPER", "w"]), c.find(A, ["SUPER", "Return"]), c.find(A, ["SUPER", "Left"]),
                 c.find(A, ["SUPER", "SHIFT", "3"]), c.find(A, ["SUPER", "3"]), c.find(A, ["SUPER", "/"]), c.find(A, ["SUPER", "CTRL", "Esc"]),
                 c.find(A, ["SUPER", "Z"]), c.find(A, ["SUPER", "SHIFT", "W"]), c.find(A, [])].map(a => a ? a.id : null));
t("free", () => [c.freeWord(["SUPER", "ALT", "X"]), c.freeWord(["SUPER", "Z"])]);
t("plan", () => [c.plan(by("panel:wifi")), c.plan(by("app:terminal")), c.plan(by("window:close")), c.plan(by("family:focus")), c.plan(by("panel:keys")), c.plan(null)]);
t("plans", () => A.filter(a => a.bind && a.do).map(a => [a.id, c.plan(a) ? c.plan(a).kind : null]));
t("delay", () => [c.delay(by("tool:screenshot")), c.delay(by("panel:wifi"))]);
t("hints", () => [c.hints(false, false, G.length).map(h => h[0]), c.hints(true, false, G.length).map(h => h[0]), c.hints(false, true, G.length).pop()]);
// The keys inside the menu, as the Keys panel reads them.
const m = {};
vm.createContext(m);
t("menuLoad", () => { vm.runInContext(fs.readFileSync(process.argv[3], "utf8").replace(/^\.pragma library\s*$/m, ""), m); return true; });
const MK = m.keys || [];
t("menuKeys", () => MK.map(k => [c.caps(k.key).map(x => x.label).join("+"), k.title, k.key]));
const S = (() => { try { return c.sheet(doc, MK); } catch (e) { return { actions: [], keyGroups: [] }; } })();
t("sheetChips", () => c.chips(S.keyGroups).map(x => [x.digit, x.title, x.id]));
t("sheetSame", () => S.actions.slice(0, A.length).every((a, i) => a === A[i]) && S.actions.length === A.length + MK.length);
t("sheetMenu", () => { const l = c.layout(S.actions, S.keyGroups, "menu", ""); return [l.flat.length, l.left[0].title, l.flat.every(a => a.keys === "menu" && !a.bind && c.plan(a) === null)]; });
t("sheetSearch", () => [c.layout(S.actions, S.keyGroups, "", "sound tile").flat.map(a => a.title), c.layout(S.actions, S.keyGroups, "", "page down").flat.map(a => a.keys), c.layout(S.actions, S.keyGroups, "", "wifi").flat.map(a => a.id)]);
t("sheetFind", () => [c.find(S.actions, ["SUPER", "Tab"]), c.find(S.actions, ["SUPER", "Esc"])].map(a => a ? a.id : null));
t("sheetHints", () => c.hints(false, false, S.keyGroups.length)[2][0]);
t("sheetEmpty", () => c.sheet(doc, []).keyGroups.length === G.length);
console.log(JSON.stringify(out));
"""
try:
    r = subprocess.run(["node", "-e", JS, os.path.join(root, "shell/services/KeysLogic.js"),
                        os.path.join(root, "system/usr/share/simurvan/actions.json"),
                        os.path.join(root, "shell/services/MenuText.js")], capture_output=True, text=True, timeout=30)
    J = json.loads(r.stdout.strip() or "{}")
except (OSError, ValueError, subprocess.TimeoutExpired):
    J = {}
g = J.get

ok("KeysLogic.js holds the pure part", kl != "" and ".pragma library" in kl)

# 1. Answer first: the keys used most, marked in actions.json.
want_top = ["shell:launcher", "app:terminal", "app:files", "window:close", "panel:keys", "power:lock"]
ok("actions.json marks the keys the panel opens on (top_keys)", doc.get("top_keys") == want_top)
ok("the top keys are the actions, in that order", g("top") == want_top and g("topBad") == ["app:terminal"])
ok("the page opens on them in large caps", "model: Actions.topKeys" in kp and "large: true" in kp and "KeysLogic.top(all, data.top_keys" in aq)
ok("a key asked about takes their place, large", 'root.mode === "top"' in kp and "font.pixelSize: Math.round(26 * Appearance.textScale)" in kp)

# 2. The groups as chips, digits switch.
ok("the groups are chips 1 to 4 and 0 for All", g("chips") == [["1", "Open", "open"], ["2", "Window", "window"], ["3", "System", "system"], ["4", "Tools", "tools"], ["0", "All", ""]])
ok("a digit picks its group, others nothing", g("digit") == ["", "open", "tools", None, None])
ok("the page's digits go through groupOfDigit", "k >= Qt.Key_0 && k <= Qt.Key_9" in kp and "KeysLogic.groupOfDigit(Actions.keysPanel.keyGroups, k - Qt.Key_0)" in kp and "model: KeysLogic.chips(Actions.keysPanel.keyGroups)" in kp)
nkeyed = len([a for a in acts if a.get("key")])
ok("All shows every key, Open and Window on the left", g("all") == [nkeyed, ["Open", "Window"], ["System", "Tools"]])
ok("All reads down the left column, then the right", g("allOrder") == ["shell:launcher", "app:terminal", "panel:keys"])
ok("one group is split in two halves under one title", g("window") == [13, 8, 6, "Window", False])
ok("a short group stays in one column", g("small") == [7, 0])  # ADR 0341: the Shelf joined Tools
ok("the list is as tall as the tallest group for every chip, All scrolls", g("tallest") == 11 and "KeysLogic.tallest(Actions.keysPanel.actions, Actions.keysPanel.keyGroups)" in kp and "NearColumns {" in kp and "Flickable {" in rd("shell/components/NearColumns.qml"))  # ADR 0405: the wallpaper changer joined System
# ADR 0315: an open builds the rows in view, not every key.
ok("each entry knows its height and its top before it is built (row 34, title 28, 2 between)", g("place") == [[[28, 0], [34, 30], [34, 66]], 0, True])
ok("an entry is near the view within 120 px of it, on either side", g("near") == [False, True, True, True, False, True])
nc = rd("shell/components/NearColumns.qml")
ok("the sheet's list builds an entry once it comes near the view and keeps it", "height: entry.modelData.h" in nc and "readonly property bool near: KeysLogic.near(entry.modelData, flick.contentY, flick.height)" in nc and "onNearChanged: if (near) seen = true" in nc and "active: entry.seen || entry.near" in nc)
ok("the chosen key is brought into view whether its row is built or not", "onOnChanged: if (on) Qt.callLater(() => flick.keepInView(entry))" in nc and 'chosen: root.selAction !== null && (root.answered || root.q !== "") ? root.selAction.id : ""' in kp and "readonly property bool on: entry ? entry.on : false" in kp)
ok("the page draws its rows in that list (NearColumns), its behaviour tested under Qt (keys_sheet_scroll_test.sh, in CI)", "NearColumns {" in kp and "columns: [root.lay.left, root.lay.right]" in kp and "# simurvan:lane arch" in rd("tests/keys_sheet_scroll_test.sh"))
ok("ADR 0315 is written and indexed", os.path.isfile(os.path.join(root, "docs/adr/0315-the-keys-sheet-builds-the-rows-in-view.md")) and "0315-the-keys-sheet-builds-the-rows-in-view.md" in open(os.path.join(root, "docs/adr/README.md")).read())
ok("the page draws the two columns of KeysLogic.layout", "KeysLogic.layout(Actions.keysPanel.actions, Actions.keysPanel.keyGroups, root.group, root.q)" in kp and "columns: [root.lay.left, root.lay.right]" in kp)

# 3. Search by a word, by a chord; move, run.
ok("a word finds a key by title or key names, any case", g("match") == [True, True, True, False, True, True])
ok("a search looks in every group, wifi finds Wi-Fi", g("search") == ["panel:wifi", "panel:wifi"] and g("searchKey") == ["panel:wifi"] and g("searchNone") == 0)
ok("Ctrl+W asks about SUPER Ctrl W", g("chordCtrlW") == ["SUPER", "CTRL", "W"])
ok("a SUPER chord the panel sees is asked as it is", g("chordSuperZ") == ["SUPER", "Z"])
ok("waiting for a key: E, Enter, / (Shift left out of a symbol), Shift+S", g("chordWait") == [["SUPER", "E"], ["SUPER", "Return"], ["SUPER", "/"], ["SUPER", "SHIFT", "S"]])
ok("a modifier alone is no chord", g("chordMod") == [])
ok("a chord is Ctrl, Alt or Super held, or any key while waiting; Shift is typing", g("isChord") == [False, False, True, True, True, True])
ok("a chord finds its action, families by pattern", g("find") == ["panel:wifi", "panel:wifi", "app:terminal", "family:focus", "family:send", "family:workspace", "panel:keys", "panel:power", None, None, None])
ok("a chord that is none is free, SUPER Alt the person's own", g("free") == ["Yours: Simurvan never binds Super Alt", "Not used"])
ok("the page looks chords up and waits on Tab", "KeysLogic.isChord(mods, false)" in kp and "KeysLogic.chordOf(k, event.text, mods, true)" in kp and "k === Qt.Key_Tab" in kp and "root.waiting = true" in kp)
ok("the page sees each key before the field types it", "forwardKeys: [catcher]" in kp and "Qt.MetaModifier" in kp)
ok("Up and Down move, Enter runs the selected key", "k === Qt.Key_Down" in kp and "root.move(1)" in kp and "k === Qt.Key_Return || k === Qt.Key_Enter" in kp and "root.run(root.selAction)" in kp)
ok("Enter runs a shell call as its key does, else asks Hyprland for the key's dispatcher",
   g("plan") == [{"kind": "ipc", "args": ["toggle", "wifi"]}, {"kind": "hypr", "expr": 'simurvan.action("app:terminal")'},
                 {"kind": "hypr", "expr": 'simurvan.action("window:close")'}, None, {"kind": "close"}, None])
plans = g("plans") or []
ok("every bound action can be run from the panel", plans and all(k in ("ipc", "hypr", "close") for _, k in plans))
ok("a picture of the screen waits for the panel to leave", g("delay") == [220, 0])
ok("Actions.run closes the panel, then runs it", "function run(a)" in aq and "Ui.close();" in aq
   and '["qs", "-p", Quickshell.shellDir, "ipc", "call", "shell"].concat(plan.args)' in aq and "Hyprland.dispatch(plan.expr)" in aq)
ok("keys.lua hands the Keys panel each key's own dispatcher", "simurvan.action = function(id) return bound[id] end" in lua and "bound[a.id] = d" in lua)
ok("keys.lua's call is the IPC the shell answers (toggle)", "function toggle(page: string)" in rd("shell/shell.qml"))
ok("the keys' words (no footer, ADR 0367)", g("hints") == [["Type", "Tab", "0–4", "↑↓", "Enter", "Esc"], ["Any key", "Esc"], ["Esc", "Clear"]] and "KeyHints" not in kp)  # ADR 0367: the panel shows no footer

# 3b. The keys inside the menu (ADR 0255): one list, MenuText.keys.
mk = g("menuKeys") or []
ok("MenuText.keys lists the keys inside the menu", g("menuLoad") is True and len(mk) >= 15 and all(t and isinstance(k, list) and k for _, t, k in mk))
ok("the panel shows them as a fifth group, Menu, on 5",
   g("sheetChips") == [["1", "Open", "open"], ["2", "Window", "window"], ["3", "System", "system"], ["4", "Tools", "tools"], ["5", "Menu", "menu"], ["0", "All", ""]]
   and g("sheetHints") == "0–5" and g("sheetEmpty") is True and g("sheetSame") is True)
ok("the group holds every menu key and runs none", g("sheetMenu") == [len(mk), "Menu", True])
ok("a word finds a menu key; a desktop key search is as before",
   (g("sheetSearch") or [[], [], []])[0] != [] and all("Sound tile" in t for t in g("sheetSearch")[0]) and "menu" in g("sheetSearch")[1] and g("sheetSearch")[2] == ["panel:wifi"])
ok("a chord pressed is still asked of the desktop's keys", g("sheetFind") == ["window:last", None])
ok("Actions builds the panel's sheet from actions.json and MenuText.keys",
   'import "MenuText.js" as MenuText' in aq and "readonly property var keysPanel: KeysLogic.sheet(data, MenuText.keys)" in aq and "KeysLogic.find(Actions.all, chord)" in kp)

# Every key the menu answers is on the list, as the chord it is: the
# menu and the pages inside its card. Each Qt key the code answers (=== or
# a range, or a case of a switch; a guard with !== leaves its key alone)
# is read with the modifiers of its own clause, the part of the condition
# around it up to an || at its level: `k === Qt.Key_Down || (ctrl && k
# === Qt.Key_J)` is plain Down and Ctrl+J. A listed chord must have the
# same Ctrl and Alt (Shift is how Backtab is pressed).
QT_TOKEN = {"Backtab": "Tab", "Return": "Enter", "Enter": "Enter", "Escape": "Esc", "PageUp": "Page Up", "PageDown": "Page Down",
            "Left": "←", "Right": "→", "Up": "↑", "Down": "↓"}
def covers(token, qt):
    want = QT_TOKEN.get(qt, qt)
    if want in "←→↑↓":
        return want in token
    m = re.fullmatch(r"(\d)–(\d)", token)
    if m and re.fullmatch(r"\d", qt):
        return int(m.group(1)) <= int(qt) <= int(m.group(2))
    return token == want
def listed(qt, mods):
    return any(covers(k[-1], qt) and set(k[:-1]) - {"SHIFT"} == mods and (qt != "Backtab" or "SHIFT" in k) for _, _, k in mk)
def clause(line, p, q):
    """The text of the conditions that hold for line[p:q]: what is joined
    to it by && out to the line's ends, leaving out every alternative of
    an || it is one side of."""
    def walk(i, step, opener, closer):
        depth, part, skip = 0, [], False
        while 0 <= i < len(line):
            c = line[i]
            if c == closer:
                depth += 1
            elif c == opener:
                if depth > 0:
                    depth -= 1
                else:
                    skip = False  # out of the group the || was in
            elif depth == 0 and c == "|" and 0 <= i + step < len(line) and line[i + step] == "|":
                skip = True
            if not skip:
                part.append(c)
            i += step
        return "".join(part[::step])
    return walk(p - 1, -1, "(", ")") + line[p:q] + walk(q, 1, ")", "(")
def modifiers(text):
    text = re.sub(r"!\s*\((?:[^()]|\([^()]*\))*\)", "", text)
    mods = set()
    if re.search(r"\bctrl\b|ControlModifier", text):
        mods.add("CTRL")
    if re.search(r"\balt\b|AltModifier", text):
        mods.add("ALT")
    return mods
menu_files = ["shell/launcher/Launcher.qml", "shell/launcher/install/InstallView.qml", "shell/launcher/appearance/AppearanceView.qml", "shell/launcher/keyboard/KeyboardView.qml", "shell/launcher/defaults/DefaultsView.qml", "shell/launcher/clipboard/ClipboardView.qml", "shell/launcher/emoji/EmojiView.qml"]
missing = set()
for f in menu_files:
    for line in rd(f).splitlines():
        for m in re.finditer(r"(?:===|>=|<=|\bcase)\s*Qt\.Key_(\w+)", line):
            mods = modifiers(clause(line, m.start(), m.end()))
            if not listed(m.group(1), mods):
                missing.add(f.split("/")[-1] + ": " + "+".join(sorted(mods) + [m.group(1)]))
ok("the clause of a key says its modifiers", [sorted(modifiers(clause(l, l.index("Qt.Key_" + k), l.index("Qt.Key_" + k) + 7 + len(k)))) for l, k in [
       ("} else if (k === Qt.Key_Down || (ctrl && k === Qt.Key_J))", "Down"), ("} else if (k === Qt.Key_Down || (ctrl && k === Qt.Key_J))", "J"),
       ("if (ctrl && (k === Qt.Key_Tab || k === Qt.Key_Backtab)) {", "Backtab"), ("} else if ((event.modifiers & Qt.AltModifier) && (event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {", "Down"),
       ("const next = x(event.key === Qt.Key_Tab && !(event.modifiers & Qt.ShiftModifier));", "Tab"), ("if (alt && win.home && k >= Qt.Key_1 && k <= Qt.Key_6) {", "6")]]
   == [[], ["CTRL"], ["CTRL"], ["ALT"], [], ["ALT"]])
ok("every key the menu answers is on the list, with its own modifiers (" + ", ".join(sorted(missing)) + ")", mk and all(rd(f) for f in menu_files) and not missing)

# docs/KEYBINDINGS.md writes the same list out, row for row.
kb = rd("docs/KEYBINDINGS.md")
sec = kb.split("\n## Inside the menu\n", 1)[1].split("\n## ", 1)[0] if "\n## Inside the menu\n" in kb else ""
rows = re.findall(r"^\| `([^`]+)` \| (.+) \|$", sec, re.M)
ok("KEYBINDINGS.md has an Inside the menu section with every menu key, as the panel shows it", mk and rows == [(c, t) for c, t, _ in mk])

# 4. The keycaps.
ok("a chord is said SUPER, Ctrl, Alt, Shift, then the key", g("ordered") == ["SUPER", "CTRL", "ALT", "SHIFT", "W"] and g("said") == "Super Ctrl W")
ok("SUPER is a symbol, the rest short names", g("caps") == [["Super", True], ["Ctrl", False], ["Esc", False]] and g("capsNames") == ["Enter", "Space", ["Super", "Shift", "S"]])
ok("KeyChord draws KeysLogic.caps, the SUPER line icon, larger", "KeysLogic.caps(root.keys)" in kc and 'name: "super"' in kc and "large ? 36 : 24" in kc and "weight: 2" in kc)
ok("the SUPER symbol is a line icon of the theme", '"super": "' in rd("shell/components/Icons.js"))
ok("one KeyChord: the panel, the bar's tips and the menu's rows", "KeyChord {" in rd("shell/components/BarTip.qml") and "KeyChord {" in rd("shell/launcher/Launcher.qml") and kp.count("KeyChord {") >= 3)
ok("the header says what the symbol is", 'keys: ["SUPER"]' in kp and 'text: "Super"' in kp)

# The rules of the shell.
ok("colours are Theme tokens only", not re.search(r'"#[0-9a-fA-F]{3,8}"', kp + kc))
ok("nothing polls: no timer on the page", "Timer" not in kp and "interval:" not in kp)
ok("not in scope: no key is rebound from the panel", "hl.bind" not in kp and "writeFile" not in kp and "setText" not in kp)
ok("the record is written and indexed", os.path.exists(os.path.join(root, "docs/adr/0229-keys-are-learnt-at-a-glance.md")) and "0229-keys-are-learnt-at-a-glance.md" in rd("docs/adr/README.md"))
print(f"shell keys: {passed[0]} passed, {len(fails)} failed")
sys.exit(1 if fails else 0)
PY
