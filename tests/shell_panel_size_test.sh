#!/usr/bin/env bash
# One width for every panel (ADR 0274): each page opened from the bar is
# drawn in a card of the same width, its height following the page up to
# one shared limit, so moving from cell to cell never jumps sideways. A page longer than the card
# scrolls inside it and keeps the focused row in view. Only a sheet
# (calendar, keys, about, new project) keeps a size of its own.
# Needs bash and python3.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
exec python3 - "$ROOT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1]) / "shell"
ui = (root / "services/Ui.qml").read_text()
panel = (root / "panels/Panel.qml").read_text()
pages = {p.stem[:-4].lower(): p.read_text() for p in (root / "panels/pages").glob("*Page.qml")}
sheets = {"calendar", "keys", "about", "project"}
passed = failed = 0
def ok(name, cond):
    global passed, failed
    if cond: passed += 1
    else:
        failed += 1; print("FAIL", name)

w = re.search(r"readonly property int panelWidth: (\d+)", ui)
h = re.search(r"readonly property int panelMaxHeight: (\d+)", ui)
ok("Ui has one panel width", w is not None)
ok("Ui has one height limit for panels", h is not None)
if w: ok("the width leaves room on a 1366 px screen and fits two columns of controls", 400 <= int(w.group(1)) <= 480)
if h: ok("the limit fits the tallest everyday page (Wi-Fi, 507 + 36) and stays under a 1080 p screen's room", 560 <= int(h.group(1)) <= 1080 - 34 - 48)
ok("the card takes Ui.panelWidth unless the page is a sheet", "width: sheet ? page.item.preferredWidth : Ui.panelWidth" in panel)
ok("the card follows its page's height up to Ui.panelMaxHeight and the screen's room; a sheet up to the room", "height: Math.min(page.item ? page.item.implicitHeight + 36 : 200, sheet ? space : Math.min(Ui.panelMaxHeight, space))" in panel)
ok("the page sits in a Flickable that scrolls only when longer", re.search(r"Flickable \{\s*id: frame", panel) is not None and "interactive: contentHeight > height + 1" in panel)
ok("the focused row is kept in view", "onFocusedChanged: frame.reveal(focused)" in panel)
ok("each newly opened page starts at its top", "frame.contentY = 0;" in panel)
ok("no fallback width from the layers file is left", "Layers.panels.width" not in panel)
for name, src in sorted(pages.items()):
    is_sheet = re.search(r"readonly property bool sheet: true", src) is not None
    has_width = re.search(r"^\s*readonly property int preferredWidth:", src, re.M) is not None
    if name in sheets:
        ok(f"{name}: is a sheet with its own width", is_sheet and has_width)
    else:
        ok(f"{name}: is a panel and sets no width of its own", not is_sheet and not has_width)
print(f"shell_panel_size_test: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
