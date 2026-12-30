#!/usr/bin/env bash
# simurvan:lane arch
# shellcheck disable=SC2016  # the QML below is written with literal $
# ADR 0348: the mouse lights rows again. ADR 0346 laid PointerWatch over
# the menu card, the panel card and the Shelf as a sibling on top
# (z 1000000) holding a HoverHandler. In Qt 6.8 the topmost item that
# takes a hover ends its delivery, so no row, tile, switch or button under
# it was ever hovered: only the keys could light anything. This drives the
# real PointerWatch, the real Feel and the real light switch from
# shell/services/Ui.qml (pointerMoved, key) with a real pointer
# (qmltestrunner, offscreen):
#
#   - a key moves: the keys have the light;
#   - the pointer moves over a Feel row, a MouseArea row and a
#     HoverHandler row inside a card that carries a PointerWatch: each is
#     hovered and lit, and the keys' light is gone;
#   - a key moves again: the pointer's light is gone, the keys' is back;
#   - with the keys holding the light, the pointer moving onto a plain row
#     (no Feel to report it) still takes it back, and PointerWatch's own
#     moved signal fires, as the Shelf needs to hide its keys' light;
#   - PointerWatch itself is a HoverHandler on the card, never an item
#     laid over it.
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; apt: qt6-declarative-dev-tools, qml6-module-qttest).
set -uo pipefail

ROOT=${SHELL_TEST_ROOT:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)}
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }

watch="$ROOT/shell/components/PointerWatch.qml"
ok "PointerWatch is a HoverHandler on the card, not an item laid over it" \
   "grep -q '^HoverHandler {' '$watch' && ! grep -q 'z:' '$watch' && ! grep -q '^Item {' '$watch'"
ok "no HoverHandler sits in an item stacked over a card" \
   "! grep -rq 'z: 1000000' '$ROOT/shell'"

RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "shell_mouse_hover_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/mouse-hover.XXXXXX")
trap '[[ -n ${KEEP:-} ]] || rm -rf -- "$work"' EXIT
mkdir -p "$work/imports/qs/services" "$work/imports/qs/components"
cp -R "$ROOT/shell/components/." "$work/imports/qs/components/"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"
printf 'module qs.services\nsingleton Theme 1.0 Theme.qml\nsingleton Ui 1.0 Ui.qml\n' >"$work/imports/qs/services/qmldir"
cat >"$work/imports/qs/services/Theme.qml" <<'QML'
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#e8794a"
    property color text: "#f2e8e2"
    property color dangerSoft: "#4a2224"
    property color glassHover: Qt.alpha(text, 0.07)
    property color glassPressed: Qt.alpha(text, 0.13)
    property color glassEdge: Qt.alpha(text, 0.12)
    property color glassSheen: Qt.alpha(text, 0.2)
    property color cursorFill: glassHover
    property color cursorEdge: glassEdge
    property int radiusSmall: 8
    property bool rounded: false
    property int radiusPill: 0
    property int rowBleed: 8
    property int glassIn: 0
    property int glassOut: 0
    property bool reducedMotion: true
}
QML
# The light switch itself, taken from the shell's Ui.qml.
python3 - "$ROOT/shell/services/Ui.qml" "$work/imports/qs/services/Ui.qml" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
def block(name):
    i = src.index("function " + name + "(")
    depth = 0
    for j in range(src.index("{", i), len(src)):
        depth += {"{": 1, "}": -1}.get(src[j], 0)
        if depth == 0:
            return src[i:j + 1]
    raise SystemExit("no " + name)
open(sys.argv[2], "w").write("pragma Singleton\nimport QtQuick\nQtObject {\n    id: root\n    property bool keysShown: false\n    property point lastPointer: Qt.point(-1, -1)\n    signal realMove\n    "
    + block("announceMove") + "\n    " + block("pointerMoved") + "\n    " + block("key") + "\n}\n")
PY

cat >"$work/tst_mouse_hover.qml" <<'QML'
import QtQuick
import QtTest
import qs.components
import qs.services

Item {
    id: top
    width: 600; height: 400
    // A card, as the menu, a panel and the Shelf carry one.
    Item {
        id: card
        anchors.fill: parent
        PointerWatch { id: watch; property int moves: 0; onMoved: moves++ }
        Item { id: feelRow; x: 20; y: 20; width: 200; height: 40; Feel { id: feel; selected: true } }
        MouseArea { id: maRow; x: 20; y: 100; width: 200; height: 40; hoverEnabled: true
            readonly property bool lit: containsMouse && !Ui.keysShown }
        Item { id: hhRow; x: 20; y: 180; width: 200; height: 40; HoverHandler { id: hh }
            readonly property bool lit: hh.hovered && !Ui.keysShown }
        Rectangle { x: 300; y: 20; width: 200; height: 200; color: "transparent"
            MouseArea { id: inner; x: 20; y: 20; width: 100; height: 40; hoverEnabled: true } }
    }
    TestCase {
        name: "MouseHover"
        when: windowShown
        function down() { keyClick(Qt.Key_Down); }
        Item { id: keys; focus: true; Keys.onPressed: e => Ui.key(e, true) }
        function glide(x, y) { mouseMove(top, x - 6, y - 4); wait(20); mouseMove(top, x, y); wait(20); }
        function test_pointer_lights_and_keys_take_it_back() {
            keys.forceActiveFocus();
            glide(500, 380);
            down();
            verify(Ui.keysShown, "a key that moves hands the light to the keys");
            verify(feel.keyed, "the keys' row is lit");
            glide(120, 40);
            verify(feel.hovered, "the Feel row under the pointer is hovered");
            verify(!Ui.keysShown, "the pointer's move took the light from the keys");
            verify(feel.lit, "the Feel row under the pointer is lit");
            verify(!feel.keyed, "the keys' light is gone");
            glide(120, 120);
            verify(maRow.containsMouse && maRow.lit, "a MouseArea row under the pointer is lit");
            glide(120, 200);
            verify(hh.hovered && hhRow.lit, "a HoverHandler row under the pointer is lit");
            glide(360, 60);
            verify(inner.containsMouse, "a row nested deeper in the card is hovered");
            down();
            verify(Ui.keysShown, "a key took the light back");
            verify(!hhRow.lit && !maRow.lit, "the pointer's light is gone");
            glide(120, 40);
            verify(feel.lit && !Ui.keysShown, "and the pointer takes it again");
        }
        // Only PointerWatch reports a move over a plain row: no Feel is
        // under the pointer to call Ui.pointerMoved for it.
        function test_watch_reports_moves_over_plain_rows() {
            keys.forceActiveFocus();
            glide(500, 380);
            down();
            verify(Ui.keysShown, "a key that moves hands the light to the keys");
            const before = watch.moves;
            glide(120, 120);
            verify(watch.moves > before, "PointerWatch reports the move over a MouseArea row");
            verify(!Ui.keysShown, "the move over a MouseArea row took the light from the keys");
            verify(maRow.lit, "the MouseArea row under the pointer is lit");
            down();
            verify(Ui.keysShown, "a key took the light back");
            const again = watch.moves;
            glide(120, 200);
            verify(watch.moves > again, "PointerWatch reports the move over a HoverHandler row");
            verify(!Ui.keysShown, "the move over a HoverHandler row took the light from the keys");
            verify(hhRow.lit, "the HoverHandler row under the pointer is lit");
        }
    }
}
QML

out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_mouse_hover.qml" 2>&1)
echo "$out" | grep -E "^(PASS|FAIL|Totals)|Actual|Loc:|error|Error" || echo "$out"
if ! grep -q "^Totals: .* 0 failed" <<<"$out" || grep -q "^FAIL" <<<"$out"; then
    fails=$((fails + 1))
fi
if [[ $fails -ne 0 ]]; then
    echo "shell_mouse_hover_test: $fails failed"
    exit 1
fi
echo "shell_mouse_hover_test: all passed"
