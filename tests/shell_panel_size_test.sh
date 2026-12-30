#!/usr/bin/env bash
# simurvan:lane arch
# One width for every panel (ADR 0274): each page opened from the bar is
# drawn in a card of the same width, its height following the page up to
# one shared limit, so moving from cell to cell never jumps sideways. A page longer than the card
# scrolls inside it and keeps the focused row in view. Only a sheet
# (calendar, keys, about, new project) keeps a size of its own.
#
# Two parts: the source (every page's width, the card's rules), and the
# card's scrolling under Qt itself (qmltestrunner, offscreen): a long page
# scrolls the least that shows the focused row, a short one never
# scrolls, a new page starts at its top.
# Needs bash, python3 and Qt 6's qmltestrunner (SIMURVAN_QMLTESTRUNNER).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
python3 - "$ROOT" <<'PY' || exit 1
import pathlib, re, sys
root = pathlib.Path(sys.argv[1]) / "shell"
ui = (root / "services/Ui.qml").read_text()
panel = (root / "panels/Panel.qml").read_text()
pages = {p.stem[:-4].lower(): p.read_text() for p in (root / "panels").glob("*/*Page.qml")}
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
ok("the page sits in the PanelFrame, as tall as the page", re.search(r"PanelFrame \{\s*id: frame", panel) is not None and "contentHeight: page.height" in panel)
ok("the focused row is kept in view", "onFocusedChanged: frame.reveal(focused)" in panel)
ok("each newly opened page starts at its top", "frame.reset();" in panel)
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

RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "shell_panel_size_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/panel-size.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
cp "$ROOT/shell/components/PanelFrame.qml" "$work/"
cat >"$work/tst_frame.qml" <<'QML'
import QtQuick
import QtTest

Item {
    id: top
    width: 440
    height: 600

    PanelFrame {
        id: frame
        width: 440
        height: 300
        contentHeight: col.height
        Column {
            id: col
            width: frame.width
            Repeater {
                id: rows
                model: 20
                Rectangle {
                    required property int index
                    width: col.width
                    height: 40
                    activeFocusOnTab: true
                }
            }
        }
    }

    TestCase {
        name: "PanelFrame"
        when: windowShown

        function test_a_long_page_scrolls_to_the_focused_row() {
            frame.reset();
            verify(frame.interactive, "800 px in 300 px scrolls");
            const row = rows.itemAt(12); // 480..520
            frame.reveal(row);
            compare(frame.contentY, 520 - 300 + 8, "the least movement, with the margin");
            frame.reveal(rows.itemAt(11)); // already shown: nothing moves
            compare(frame.contentY, 228);
            frame.reveal(rows.itemAt(2)); // above: back up to it
            compare(frame.contentY, 80 - 8);
            frame.reveal(rows.itemAt(19)); // the last: never past the end
            compare(frame.contentY, 800 - 300);
        }
        function test_a_new_page_starts_at_its_top() {
            frame.reveal(rows.itemAt(19));
            verify(frame.contentY > 0);
            frame.reset();
            compare(frame.contentY, 0);
        }
        function test_a_short_page_never_scrolls() {
            frame.reset();
            rows.model = 5; // 200 px in 300 px
            tryVerify(() => !frame.interactive, 1000, "200 px in 300 px does not scroll");
            frame.reveal(rows.itemAt(4));
            compare(frame.contentY, 0);
            rows.model = 20;
            tryVerify(() => frame.interactive, 1000);
        }
        function test_an_item_off_the_page_moves_nothing() {
            frame.reset();
            frame.reveal(top);
            compare(frame.contentY, 0);
            frame.reveal(null);
            compare(frame.contentY, 0);
        }
    }
}
QML
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -input "$work/tst_frame.qml" -import "$work" 2>&1 | tail -n 12
exit "${PIPESTATUS[0]}"
