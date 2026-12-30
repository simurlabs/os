#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0372 (note): every light is a closed box, checked on the real parts
# laid out by Qt (qmltestrunner, offscreen): a ScrollList as the menu's
# pages use it (bleed: Theme.rowRoom) inside a clipping frame placed on a
# fractional pixel, rows wearing the real Feel and the list's one
# GlideGlass. The pointer comes onto a row; the glass that answers must lie
# wholly inside the clip, a pixel to spare at each side, and the drawn
# frame (grabbed, its edge drawn opaque red) must show all four of its
# edges. With no bleed (as before the fix) the left and right edges are
# missing from the frame, which the test also proves, so it cannot pass by
# accident.
#
# Needs Qt 6's qmltestrunner (Arch: qt6-declarative).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "closed_edges_drawn_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/closed-edges.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/imports/qs/services" "$work/imports/qs/components"
for f in ScrollList GlideGlass Feel Light; do
    cp "$ROOT/shell/components/$f.qml" "$work/imports/qs/components/"
done
printf 'module qs.components\nScrollList 1.0 ScrollList.qml\nGlideGlass 1.0 GlideGlass.qml\nFeel 1.0 Feel.qml\nLight 1.0 Light.qml\n' >"$work/imports/qs/components/qmldir"
printf 'module qs.services\nsingleton Theme 1.0 Theme.qml\nsingleton Ui 1.0 Ui.qml\n' >"$work/imports/qs/services/qmldir"
# The bleed is read from the shell's own Theme, so a change there is seen.
bleed=$(sed -n 's/^ *readonly property int rowBleed: \([0-9]*\).*/\1/p' "$ROOT/shell/services/Theme.qml")
[[ -n $bleed ]] || { echo "closed_edges_drawn_test: Theme.rowBleed not found" >&2; exit 1; }
grep -qF 'readonly property int rowRoom: rowBleed + 1' "$ROOT/shell/services/Theme.qml" || { echo "closed_edges_drawn_test: Theme.rowRoom is not rowBleed + 1" >&2; exit 1; }
room=$((bleed + 1))
cat >"$work/imports/qs/services/Theme.qml" <<THEME
pragma Singleton
import QtQuick
QtObject {
    readonly property int rowBleed: $bleed
    readonly property int rowBleedY: 2
    readonly property int rowRoom: $room
    readonly property real radiusSmall: 0
    readonly property bool reducedMotion: true
    readonly property int glassIn: 0
    readonly property int glassOut: 0
    readonly property int glide: 0
    readonly property color text: "#ffffff"
    readonly property color accent: "#4a90d9"
    readonly property color glassHover: "transparent"
    readonly property color glassPressed: "#1effffff"
    // The edge alone, opaque red, so the drawn frame shows exactly
    // where it is; no fill, no sheen.
    readonly property color glassEdge: "#ff0000"
    readonly property color glassSheen: "transparent"
    readonly property color cursorFill: "#12ffffff"
    readonly property color cursorEdge: "#33ffffff"
    readonly property color dangerSoft: "#33ff0000"
}
THEME
cat >"$work/imports/qs/services/Ui.qml" <<'UI'
pragma Singleton
import QtQuick
QtObject {
    property bool keysShown: false
    function pointerMoved(p) {}
}
UI
cat >"$work/tst_closed_edges.qml" <<'QML'
import QtQuick
import QtTest
import qs.components
import qs.services

Item {
    id: top
    width: 640
    height: 360
    Rectangle {
        anchors.fill: parent
        color: "black"
    }
    // The menu's page area: clipped, on a fractional pixel (as at 125 %).
    Item {
        id: frame
        x: 36.4
        y: 24.6
        width: 401.2
        height: 300
        clip: true
        ScrollList {
            id: list
            anchors.fill: parent
            maxHeight: height
            bleed: Theme.rowRoom
            spacing: 0
            Repeater {
                id: rows
                model: 3
                Item {
                    width: parent ? parent.width : 0
                    height: 40
                    Feel {}
                }
            }
        }
    }
    TestCase {
        name: "ClosedEdges"
        when: windowShown
        function glassOf(l) {
            const all = Array.from(l.children).concat(Array.from(l.contentItem.children));
            for (let i = 0; i < all.length; i++) {
                const c = all[i];
                if (c.target !== undefined && c.at !== undefined)
                    return c;
            }
            return null;
        }
        function inside(g, margin) {
            const p = g.mapToItem(frame, 0, 0);
            return p.x >= margin && p.x + g.width <= frame.width - margin;
        }
        // Whether the frame shows red near (x, y), within a pixel.
        function red(img, x, y) {
            for (let dx = -1; dx <= 1; dx++)
                for (let dy = -1; dy <= 1; dy++) {
                    const c = img.pixel(Math.round(x) + dx, Math.round(y) + dy);
                    if (c.r > 0.5 && c.g < 0.3 && c.b < 0.3)
                        return true;
                }
            return false;
        }
        // The four edges of the glass as drawn, checked at their middles.
        function edges(g) {
            for (let i = 0; i < 40 && g.opacity < 1; i++)
                wait(50);
            verify(g.opacity === 1 && g.visible, "the glass is shown: opacity " + g.opacity + " visible " + g.visible);
            wait(50);
            const img = grabImage(top);
            const p = g.mapToItem(top, 0, 0);
            const midX = p.x + g.width / 2, midY = p.y + g.height / 2;
            return {
                left: red(img, p.x + 0.5, midY),
                right: red(img, p.x + g.width - 0.5, midY),
                top: red(img, midX, p.y + 0.5),
                bottom: red(img, midX, p.y + g.height - 0.5)
            };
        }
        function hoverRow(i) {
            const row = rows.itemAt(i);
            verify(row !== null, "row " + i);
            mouseMove(row, row.width / 2, row.height / 2);
            tryVerify(() => list.glideTarget !== null, 2000, "the pointer's row takes the glass");
            wait(50);
        }
        function test_a_glass_is_a_closed_box() {
            hoverRow(1);
            const g = glassOf(list);
            verify(g !== null, "the list's glass");
            verify(g.width > 0 && g.height > 0, "the glass is drawn");
            verify(inside(g, 1), "all edges inside the clip, a pixel to spare: x " + g.mapToItem(frame, 0, 0).x + " w " + g.width + " of " + frame.width);
            const e = edges(g);
            verify(e.left && e.right && e.top && e.bottom, "all four edges drawn: " + JSON.stringify(e));
        }
        function test_b_without_bleed_the_edges_are_cut() {
            mouseMove(top, 600, 350);
            list.bleed = 0;
            list.glideTarget = null;
            wait(100);
            hoverRow(2);
            const g = glassOf(list);
            verify(!inside(g, 1), "with no room the glass reaches past the clip (the bug this guards)");
            const e = edges(g);
            verify(e.top && e.bottom && !e.left && !e.right, "drawn, its sides are cut by the clip: " + JSON.stringify(e));
            list.bleed = Theme.rowRoom;
        }
    }
}
QML
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_closed_edges.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|Totals)|Loc:|Actual|Expected|rror' "$work/out"
if ((rc != 0)); then
    echo "closed_edges_drawn_test: failed (exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "closed edges drawn: passed"
