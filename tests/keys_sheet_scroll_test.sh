#!/usr/bin/env bash
# simurvan:lane arch
# The Keys sheet builds the rows in view (ADR 0315), under Qt itself
# (qmltestrunner, offscreen, software renderer), on the sheet's own list
# (shell/components/NearColumns.qml) with the sheet's own places
# (KeysLogic.layout over actions.json):
#  - an open builds the entries near the view, not every key;
#  - an entry built stays built, the same item, when the list scrolls away
#    and back;
#  - every entry keeps its place built or not (the columns never move);
#  - the chosen key below the view is scrolled to, built and shown whole;
#    above the view, the same.
# Needs bash and Qt 6's qmltestrunner (SIMURVAN_QMLTESTRUNNER).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "keys_sheet_scroll_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }
work=$(mktemp -d "${TMPDIR:-/tmp}/keys-sheet.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/components" "$work/services" "$work/t"
cp "$ROOT/shell/components/NearColumns.qml" "$work/components/"
sed '/^\.pragma library/d' "$ROOT/shell/services/KeysLogic.js" > "$work/services/KeysLogic.js"
cp "$ROOT/shell/services/MenuText.js" "$work/services/"
# actions.json, as a JS file the test reads; the sheet is KeysLogic.sheet
# over it and the menu's own keys, as the panel builds it.
python3 - "$ROOT" "$work/t/doc.js" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1] + "/system/usr/share/simurvan/actions.json", encoding="utf-8"))
open(sys.argv[2], "w", encoding="utf-8").write(".pragma library\nvar doc = " + json.dumps(doc) + ";\n")
PY
cat >"$work/t/tst_sheet.qml" <<'QML'
import QtQuick
import QtTest
import "../components"
import "../services/KeysLogic.js" as KeysLogic
import "../services/MenuText.js" as MenuText
import "doc.js" as Doc

Item {
    id: harness
    width: 900
    height: 700
    readonly property var keysSheet: KeysLogic.sheet(Doc.doc, MenuText.keys)
    readonly property var lay: KeysLogic.layout(harness.keysSheet.actions, harness.keysSheet.keyGroups, "", "")
    property var view: null

    Component {
        id: listComp
    NearColumns {
        width: 760
        height: 300
        columns: [harness.lay.left, harness.lay.right]
        title: Component {
            Rectangle {
                readonly property Item entry: parent
                color: "grey"
            }
        }
        row: Component {
            Rectangle {
                readonly property Item entry: parent
                readonly property string id: entry.modelData.action.id
                color: entry.on ? "orange" : "white"
            }
        }
    }
    }

    TestCase {
        name: "KeysSheet"
        when: windowShown

        function entries() {
            const out = [];
            for (let c = 0; c < 2; c++)
                for (let i = 0; i < harness.view.columns[c].length; i++)
                    out.push({ c: c, i: i, e: harness.view.entryAt(c, i), d: harness.view.columns[c][i] });
            return out;
        }
        function built() {
            return entries().filter(x => x.e.status === Loader.Ready).length;
        }
        function shownWhole(e) {
            const p = e.mapToItem(harness.view, 0, 0);
            return p.y >= -0.5 && p.y + e.height <= harness.view.height + 0.5;
        }
        // A sheet just opened, for each test.
        function init() {
            harness.view = createTemporaryObject(listComp, harness);
            verify(harness.view !== null);
        }

        function test_1_an_open_builds_the_entries_near_the_view() {
            const all = entries();
            verify(all.length >= 55, "the sheet has its keys: " + all.length);
            const near = all.filter(x => x.d.top <= harness.view.height + KeysLogic.NEAR).length;
            compare(built(), near, "only the entries within reach of the view");
            verify(built() <= all.length / 2, built() + " of " + all.length);
        }
        function test_2_every_entry_keeps_its_place_built_or_not() {
            for (const x of entries()) {
                compare(x.e.y, x.d.top, "entry " + x.c + "/" + x.i + " at its top");
                compare(x.e.height, x.d.h);
            }
            compare(harness.view.contentHeight, Math.max(...entries().map(x => x.d.top + x.d.h)));
        }
        function test_3_a_row_built_stays_built_when_scrolled_away_and_back() {
            const first = harness.view.entryAt(0, 1);
            const item = first.item;
            verify(item !== null);
            harness.view.contentY = harness.view.contentHeight - harness.view.height;
            wait(0);
            harness.view.contentY = 0;
            wait(0);
            compare(first.status, Loader.Ready);
            verify(first.item === item, "the same row, not built again");
            const last = harness.view.entryAt(0, harness.view.columns[0].length - 1);
            compare(last.status, Loader.Ready, "the rows scrolled past were built and kept");
        }
        function test_4_the_chosen_key_below_the_view_is_scrolled_to_and_built() {
            const col = harness.view.columns[0];
            const i = col.length - 1;
            const e = harness.view.entryAt(0, i);
            compare(e.status, Loader.Null, "not built before");
            harness.view.chosen = col[i].action.id;
            tryVerify(() => e.status === Loader.Ready && shownWhole(e), 1000, "built and shown whole");
            verify(harness.view.contentY > 0);
            compare(e.item.color, Qt.color("orange"), "drawn as chosen");
            // Above the view: back up to it.
            harness.view.chosen = col[1].action.id;
            tryVerify(() => shownWhole(harness.view.entryAt(0, 1)), 1000);
        }
    }
}
QML
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -input "$work/t/tst_sheet.qml" -import "$work" 2>&1 | tail -n 14
exit "${PIPESTATUS[0]}"
