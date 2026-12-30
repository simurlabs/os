#!/usr/bin/env bash
# The Fonts room (ADR 0339), as the files have it: a Fonts tile in
# System's Look section opens a page of the card that goes back to System;
# the page is a header with its name alone, one search and one list, each
# name in its own face, a quiet New, a tick for the system font; no key
# hints, no tabs, no preview, no accent line; the code font is not chosen
# here; Persian falls back to Vazirmatn in the backend.
#
#   tests/fonts_keys_test.sh   (keys, qmltestrunner)
#   tests/shell_fonts_test.sh  (this, files)
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY'
import re, sys, os
root = sys.argv[1]
def read(p): return open(os.path.join(root, p), encoding="utf-8").read()
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond:
        passed += 1; print("ok   " + name)
    else:
        failed += 1; print("FAIL " + name)

L = read("shell/launcher/Launcher.qml")
sv = read("shell/launcher/system/SystemView.qml")
fv = read("shell/launcher/fonts/FontsView.qml")
svc = read("shell/services/Fonts.qml")
rs = read("crates/simurvan-cli/src/font_panel.rs")
main = read("crates/simurvan-cli/src/main.rs")

look = sv[sv.index('title: "Look"'):sv.index('title: "Input"')]
ok("0339: Look has a Fonts tile that opens the Fonts page, its word the font in use", 'id: "page:fonts"' in look and 'title: "Fonts"' in look and "note: Fonts.sans" in look)
ok("0339: the card loads the Fonts page on this screen only, back through closePage",
   'active: Ui.menuPage === "fonts" && win.onThisScreen' in L and re.search(r"sourceComponent: FontsView \{\s*focus: true\s*onBack: win\.closePage\(\)", L) is not None)
ok("0339: the keys reach the Fonts page", 'Ui.menuPage === "fonts" ? fontsView.item' in L)
ok("0339: the header is the name alone", 'text: "Fonts"' in fv and "subtitle" not in fv.lower() and fv.count("Label {") <= 3)
ok("0339: one search and one list", fv.count("Field {") == 1 and fv.count("Repeater {") == 1 and 'placeholder: "Search fonts"' in fv)
ok("0339: each name drawn in its own face", "font.family: row.modelData.family" in fv)
ok("0339: a quiet New for a font installed since the last look", 'text: "New"' in fv and "row.modelData.fresh === true" in fv)
ok("0339: a tick marks the system font", 'name: "check"' in fv and "visible: row.used" in fv and "row.modelData.family === Fonts.sans" in fv)
ok("0339: Enter, Space or a click sets it", "Fonts.set(f.family)" in fv and "Qt.Key_Return" in fv and "Qt.Key_Space" in fv and "root.choose(row.index)" in fv)
ok("0339 (Saman): no key hints, no tabs, no preview card, no code-font choice",
   "KeyHints" not in fv and "Segmented" not in fv and "TabBar" not in fv and "preview" not in fv.lower() and '"mono"' not in fv)
ok("0339 (Saman): no accent line at the row's start, a soft fill for the lit row",
   "row.chosen && Ui.keysShown ? Theme.cursorFill" in fv and not re.search(r"width:\s*[0-9]+\s*\n\s*height: parent.height\s*\n\s*color: Theme.accent\b", fv))
ok("0339: Esc closes the menu, Backspace with no words goes back", "Ui.launcherOpen = false" in fv and 'k === Qt.Key_Backspace && field.text === ""' in fv and "root.back()" in fv)
ok("0339: the lit row stays in sight", "function reveal()" in fv and "onAtChanged: Qt.callLater(root.reveal)" in fv)
ok("0185: no number radius in the room", not re.search(r"^\s*radius: [0-9]", fv, re.M))
ok("0339: the service reads `simurvan font list --json` and sets the interface font only",
   '["simurvan", "font", "list", "--json"]' in svc and '["simurvan", "font", "set", "--interface", family]' in svc and "--mono" not in svc)
ok("0339: a choice that could not be kept goes back, with the reason", "root.sans = setter.was;" in svc)
ok("0339: the backend is a subcommand", "mod font_panel;" in main and "Font(FontCmd)" in main)
ok("0339: Persian falls back to Vazirmatn; code font JetBrains Mono by default",
   'PERSIAN: &str = "Vazirmatn"' in rs and 'DEFAULT_MONO: &str = "JetBrains Mono"' in rs and 'DEFAULT_INTERFACE: &str = "Inter"' in rs)
ok("0339: the one fontconfig file, written atomically", "60-simurvan-fonts.conf" in rs and "write_text(" in rs and "fn write_atomic(" not in rs)
ok("0339: only fonts that can write the whole interface: Latin, proportional, no colour/symbol, upright Regular and Bold",
   '":lang=en"' in rs and "f.spacing >= 100" in rs and "f.color" in rs and "is_symbol_name" in rs and "upright(faces, 80.0)" in rs and "upright(faces, 200.0)" in rs)
ok("0339: the font in use stays, marked", "fits: false" in rs)
th = read("shell/services/Theme.qml")
cli = read("docs/CLI.md")
fk = read("tests/fonts_keys_test.sh")
ok("0339 review: the shell writes in the font chosen", 'readonly property string font: Fonts.sans || "Inter"' in th)
ok("0339 review: the fonts in use are read at the start from the file alone, nothing marked seen", '"font", "current", "--json"' in svc and "current.running = true;" in svc and "FontCmd::Current" in main and "pub fn current_cmd(" in rs)
ok("0339 review: a read takes the choice before the list, and never a choice older than the last one made", svc.index("root.take(j, lister.startedAt);") < svc.index("root.fonts = root.keepInUse(j.fonts || []);") and "if (startedAt !== root.chosen || setter.running)" in svc and "root.chosen++;" in svc)
ok("0339 review: every font command has a row in docs/CLI.md", all(f"`simurvan font {c}" in cli for c in ("list", "current", "set")))
ok("0339 review: the key test runs offscreen, as CI has no display", "QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software" in fk)
ok("0339 review: a write keeps the defaults only for a missing file; an unreadable one stops it", "fn current_for_write(" in rs and "ErrorKind::NotFound" in rs and "current_for_write(&path)" in rs)
ok("0339 review: a choice made while one is written is written next, the latest staying", "root.pending = family;" in svc and "Qt.callLater(root.write, next);" in svc)
ok("0339 review: the list's error and the choice's error are apart; a list read again clears its own", "root.listError = \"\";" in svc and "readonly property string error: root.setError !== \"\" ? root.setError : root.listError" in svc)
ok("0339 review: the font in use keeps its row whatever the list read", "root.fonts = root.keepInUse(j.fonts || []);" in svc)
ok("0339 review: a choice kept clears an earlier failure", "setter.was = setter.writing;\n                root.setError = \"\";" in svc)
print(f"shell fonts: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
