#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0350: a panel slider's knob fits inside its row's light. The real
# VolumeRow (Sound and Display: volume, microphone, apps, brightness) is
# laid out by Qt's own qmltestrunner on the offscreen platform; at both
# ends and the middle of its travel, at rest, chosen by the keys and
# breathing with an app's sound, the knob and its halo must sit inside
# the row's glass (Feel) with at least Theme.sliderInset on every side,
# round corners included. Logical pixels, so scale 1 and 2 alike.
#
#   tests/slider_fit_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative; apt: qt6-declarative-dev-tools, qml6-module-qttest).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "slider_fit_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/slider-fit.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components"
cp -R "$ROOT/shell/components/." "$work/imports/qs/components/"
# The app's own icon needs Quickshell; a stand-in of its size will do.
cat >"$work/imports/qs/components/AppMark.qml" <<'EOF'
import QtQuick
Item { property var row: null; property int size: 16 }
EOF
cp "$ROOT/shell/services/Sound.js" "$work/imports/qs/services/Sound.js"
{
    echo "module qs.components"
    for f in "$work"/imports/qs/components/*.qml; do
        b=$(basename "$f" .qml)
        echo "$b 1.0 $b.qml"
    done
} >"$work/imports/qs/components/qmldir"

cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
singleton Appearance 1.0 Appearance.qml
singleton Ui 1.0 Ui.qml
EOF
# The slider's own tokens come from the shell's real Theme.
tokens=$(grep -E '^\s*readonly property int (slider[A-Za-z]*|rowBleed[A-Za-z]*|radiusSmall):' "$ROOT/shell/services/Theme.qml")
cat >"$work/imports/qs/services/Theme.qml" <<EOF
pragma Singleton
import QtQuick
QtObject {
    property color accent: "#e8794a"
    property color surface: "#1f1a18"
    property color raised: "#2a2421"
    property color border: "#3a322e"
    property color text: "#f2e8e2"
    property color subtext: "#cbbcb3"
    property color muted: "#8f817a"
    property color warning: "#e0b05b"
    property color success: "#7fbf7a"
    property color danger: "#e0565b"
    property color dangerSoft: "#4a2224"
    property color glassHover: Qt.alpha(text, 0.07)
    property color glassPressed: Qt.alpha(text, 0.13)
    property color glassEdge: Qt.alpha(text, 0.12)
    property color glassSheen: Qt.alpha(text, 0.2)
    property color cursorFill: glassHover
    property color cursorEdge: glassEdge
    property int glassIn: 0
    property int glassOut: 0
    property int motion: 0
    property int motionFast: 0
    property bool dark: true
    property bool reducedMotion: true
    property string font: "Inter"
$tokens
}
EOF
cat >"$work/imports/qs/services/Appearance.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property real textScale: 1 }
EOF
cat >"$work/imports/qs/services/Ui.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { signal realMove; property bool keysShown: false; property bool rightToLeft: false; function key(event, letters) { keysShown = true; } function pointerMoved(p) {} }
EOF

cat >"$work/tst_slider_fit.qml" <<'EOF'
import QtQuick
import QtTest
import qs.components
import qs.services

Item {
    id: top
    width: 420
    height: 200
    Item { id: other; focus: true; width: 1; height: 1; activeFocusOnTab: true }
    VolumeRow { id: row; x: 20; y: 20; width: 360; title: "Speakers" }
    SignalSpy { id: mutes; target: row; signalName: "muteToggled" }
    SignalSpy { id: moves; target: row; signalName: "moved" }

    TestCase {
        name: "SliderFit"
        when: windowShown
        function findChild(item, name) {
            if (!item) return null;
            if (item.objectName === name) return item;
            const kids = item.children || [];
            for (let i = 0; i < kids.length; i++) {
                const r = findChild(kids[i], name);
                if (r) return r;
            }
            return null;
        }
        function rectIn(item) {
            const p = item.mapToItem(row, 0, 0);
            return { x: p.x, y: p.y, w: item.width, h: item.height };
        }
        // The round footprint (knob, or its halo when shown) inside the
        // glass, `need` px clear of every edge and of the round corners.
        function check(tag) {
            wait(0);
            const fill = findChild(row, "rowGlass");
            const knob = findChild(row, "sliderKnob");
            const halo = findChild(row, "sliderHalo");
            verify(fill !== null, tag + ": the row's glass is found");
            verify(knob !== null, tag + ": the knob is found");
            const need = Theme.sliderInset !== undefined ? Theme.sliderInset : 6;
            const f = rectIn(fill);
            let parts = [rectIn(knob)];
            if (halo && halo.visible) parts.push(rectIn(halo));
            for (const k of parts) {
                const r = k.w / 2, cx = k.x + r, cy = k.y + k.h / 2;
                const left = k.x - f.x, right = f.x + f.w - (k.x + k.w);
                const topG = k.y - f.y, bottom = f.y + f.h - (k.y + k.h);
                verify(left >= need - 0.01, tag + ": left gap " + left + " >= " + need);
                verify(right >= need - 0.01, tag + ": right gap " + right + " >= " + need);
                verify(topG >= need - 0.01, tag + ": top gap " + topG + " >= " + need);
                verify(bottom >= need - 0.01, tag + ": bottom gap " + bottom + " >= " + need);
                const R = fill.radius;
                const ccx = Math.min(Math.max(cx, f.x + R), f.x + f.w - R);
                const ccy = Math.min(Math.max(cy, f.y + R), f.y + f.h - R);
                if (ccx !== cx && ccy !== cy) {
                    const d = Math.hypot(cx - ccx, cy - ccy);
                    verify(d + r + need <= R + 0.01, tag + ": clear of the round corner");
                }
            }
            return f;
        }
        function test_fits() {
            const cases = [[100, 0], [100, 50], [100, 100], [150, 0], [150, 100], [150, 150]];
            for (const sel of [false, true]) {
                for (const pulse of [0, 1]) {
                    for (const c of cases) {
                        if (sel) row.forceActiveFocus(); else other.forceActiveFocus();
                        row.max = c[0]; row.value = c[1]; row.pulse = pulse; row.muted = false;
                        check((sel ? "keyed" : "hover") + " max " + c[0] + " value " + c[1] + " pulse " + pulse);
                    }
                }
            }
        }
        // Even: the gap round the knob at its ends is the same left,
        // right and below (within a pixel), whatever the row's width.
        function test_even() {
            other.forceActiveFocus();
            row.max = 100; row.pulse = 0;
            for (const w of [280, 360, 520]) {
                row.width = w;
                row.value = 0; wait(0);
                const f = rectIn(findChild(row, "rowGlass")), k = rectIn(findChild(row, "sliderKnob"));
                const left = k.x - f.x, bottom = f.y + f.h - (k.y + k.h);
                row.value = 100; wait(0);
                const k2 = rectIn(findChild(row, "sliderKnob"));
                const right = f.x + f.w - (k2.x + k2.w);
                verify(Math.abs(left - right) <= 1, "width " + w + ": left " + left + " = right " + right);
                verify(Math.abs(left - bottom) <= 1, "width " + w + ": left " + left + " = bottom " + bottom);
            }
            row.width = 360;
        }
        // The mute icon's click area and the slider's never overlap: a
        // click anywhere on the icon's target mutes and leaves the level
        // alone, and just below it the slider takes the hand (PR 409).
        function test_mute_apart() {
            other.forceActiveFocus();
            row.max = 100; row.value = 50; row.pulse = 0; row.muted = false;
            wait(0);
            const icon = findChild(row, "muteIcon");
            const hit = findChild(row, "muteMouse");
            const grab = findChild(row, "sliderMouse");
            verify(icon !== null && hit !== null && grab !== null, "the mute and slider click areas are found");
            const h = hit.mapToItem(row, 0, 0), g = grab.mapToItem(row, 0, 0);
            verify(h.y + hit.height <= g.y + 0.01, "the mute target (to " + (h.y + hit.height) + ") ends before the slider's (from " + g.y + ")");
            const cx = h.x + hit.width / 2;
            for (const y of [h.y + 1, h.y + hit.height / 2, h.y + hit.height - 1]) {
                mutes.clear(); moves.clear();
                mouseClick(row, cx, y);
                compare(mutes.count, 1, "a click at y " + y + " on the mute icon mutes");
                compare(moves.count, 0, "a click at y " + y + " on the mute icon leaves the level");
            }
            mutes.clear(); moves.clear();
            mouseClick(row, cx, g.y + 1);
            compare(mutes.count, 0, "just below the mute icon the slider takes the click");
            compare(moves.count, 1, "just below the mute icon the click sets the level");
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_slider_fit.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|Totals)|Loc:|Actual|Expected' "$work/out"
if ((rc != 0)); then
    echo "slider_fit_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "slider fit: passed"
