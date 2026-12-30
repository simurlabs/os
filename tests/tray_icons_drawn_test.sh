#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0376, drawn: the real TrayIcon under Qt's qmltestrunner (offscreen),
# with small stand-ins for Quickshell, on the software renderer and the
# default one, the frame grabbed. A white one-colour icon (as Telegram's)
# is drawn in the theme's text colour; a
# coloured logo and a grey icon with a small red badge keep their colours;
# a name the theme lacks is drawn from the app's desktop entry, never the
# checkerboard, also when the desktop entries are scanned after the icon
# appears. Needs Qt 6's qmltestrunner (Arch: qt6-declarative).
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "tray_icons_drawn_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/tray-icons.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

# Test icons, 22 x 22 RGBA PNGs written with the standard library.
python3 - "$work" <<'PY'
import struct, sys, zlib
out = sys.argv[1]
def png(name, pixel):
    w = h = 22
    raw = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(w)) for y in range(h))
    def chunk(k, d):
        return struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d) & 0xffffffff)
    data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) \
        + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    open(f"{out}/{name}.png", "wb").write(data)
plane = lambda x, y: 4 <= x <= 17 and 6 <= y <= 15
png("white", lambda x, y: (250, 250, 250, 255) if plane(x, y) else (0, 0, 0, 0))
png("logo", lambda x, y: ((42, 171, 238, 255) if x < 11 else (255, 255, 255, 255)) if plane(x, y) else (0, 0, 0, 0))
png("badge", lambda x, y: (220, 30, 30, 255) if 15 <= x <= 18 and 2 <= y <= 5 else ((20, 20, 20, 255) if plane(x, y) else (0, 0, 0, 0)))
png("entry", lambda x, y: (200, 80, 160, 255) if plane(x, y) else (0, 0, 0, 0))
png("any", lambda x, y: (120, 120, 200, 255) if plane(x, y) else (0, 0, 0, 0))
# Quickshell's missing-icon checkerboard, as its provider draws it.
png("checker", lambda x, y: (208, 32, 208, 255) if ((x // 11) + (y // 11)) % 2 else (16, 16, 16, 255))
# A white bar twice as wide as tall, filling its whole picture.
def wide(name):
    import struct as s2
    w, h = 22, 11
    raw = b"".join(b"\0" + bytes([250, 250, 250, 255]) * w for _ in range(h))
    def chunk(k, d):
        return s2.pack(">I", len(d)) + k + d + s2.pack(">I", zlib.crc32(k + d) & 0xffffffff)
    open(f"{out}/{name}.png", "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", s2.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
wide("wide")
PY

mkdir -p "$work/imports/qs/services" "$work/imports/qs/components" "$work/imports/Quickshell/Widgets"
cp "$ROOT/shell/components/TrayIcon.qml" "$ROOT/shell/components/TrayLook.js" "$work/imports/qs/components/"
printf 'module qs.components\nTrayIcon 1.0 TrayIcon.qml\n' >"$work/imports/qs/components/qmldir"
printf 'module qs.services\nsingleton Theme 1.0 Theme.qml\n' >"$work/imports/qs/services/qmldir"
cat >"$work/imports/qs/services/Theme.qml" <<'THEME'
pragma Singleton
import QtQuick
QtObject {
    readonly property int barIcon: 16
    readonly property color text: "#1a1d24"
}
THEME
printf 'module Quickshell\nsingleton Quickshell 1.0 Quickshell.qml\nsingleton DesktopEntries 1.0 DesktopEntries.qml\n' >"$work/imports/Quickshell/qmldir"
# The theme has "entry-icon" and "application-x-executable"; the desktop
# entry of the app "elisa" names "entry-icon".
cat >"$work/imports/Quickshell/Quickshell.qml" <<QS
pragma Singleton
import QtQuick
QtObject {
    function iconPath(name, check) {
        const known = { "entry-icon": "file://$work/entry.png", "application-x-executable": "file://$work/any.png" };
        const p = known[name] || "";
        return check === true ? p : (p || known["application-x-executable"]);
    }
}
QS
cat >"$work/imports/Quickshell/DesktopEntries.qml" <<'DE'
pragma Singleton
import QtQuick
QtObject {
    property bool loaded: false
    readonly property QtObject applications: QtObject {
        property var values: []
    }
    // Like Quickshell: nothing found until the entries are scanned.
    function heuristicLookup(name) { return loaded && name === "elisa" ? { icon: "entry-icon" } : null; }
    function load() { loaded = true; applications.values = [{ id: "org.kde.elisa" }]; }
}
DE
printf 'module Quickshell.Widgets\nIconImage 1.0 IconImage.qml\n' >"$work/imports/Quickshell/Widgets/qmldir"
cat >"$work/imports/Quickshell/Widgets/IconImage.qml" <<'II'
import QtQuick
Image { property real implicitSize: 0; width: implicitSize; height: implicitSize; sourceSize.width: implicitSize; sourceSize.height: implicitSize }
II

cat >"$work/tst_tray_icons.qml" <<QML
import QtQuick
import QtQuick.Window
import QtTest
import Quickshell
import qs.components

Item {
    id: top
    width: 240
    height: 140
    Rectangle {
        anchors.fill: parent
        color: "#e8e8e8"
    }
    // Four to a row, so at 200 % every icon is in the frame's corner.
    Grid {
        columns: 4
        spacing: 8
        TrayIcon { id: white; source: "file://$work/white.png" }
        TrayIcon { id: logo; source: "file://$work/logo.png" }
        TrayIcon { id: badge; source: "file://$work/badge.png" }
        TrayIcon { id: missing; source: "image://icon/elisa"; appId: "elisa" }
        TrayIcon { id: nothing; source: "image://icon/nowhere"; appId: "nobody" }
        // As an icon name that came back as the checkerboard (a file stands
        // in for Quickshell's provider here).
        TrayIcon { id: checker; source: "file://$work/checker.png"; appId: "nobody"; mayBePlaceholder: true }
        // The same picture sent by the app itself is drawn as sent.
        TrayIcon { id: sent; source: "file://$work/checker.png"; appId: "nobody" }
        TrayIcon { id: wide; source: "file://$work/wide.png" }
    }
    TestCase {
        name: "TrayIcons"
        when: windowShown
        // The colour drawn at the middle of an icon, from the window's frame.
        function middle(item, fx, fy) {
            wait(50);
            const img = grabImage(top);
            const p = item.mapToItem(top, item.width * (fx || 0.5), item.height * (fy || 0.5));
            // The frame is in the window's pixels (twice as many at 200 %),
            // from its top-left corner.
            const k = Screen.devicePixelRatio > 0 ? Screen.devicePixelRatio : 1;
            return img.pixel(Math.floor(p.x * k), Math.floor(p.y * k));
        }
        function test_a_white_icon_wears_the_text_colour() {
            tryVerify(() => white.oneColour, 3000, "the white icon is read as one colour");
            const c = middle(white);
            verify(Math.abs(c.r - 0x1a / 255) < 0.08 && Math.abs(c.g - 0x1d / 255) < 0.08 && Math.abs(c.b - 0x24 / 255) < 0.08,
                   "drawn in Theme.text on the frame, not white and not gone: " + c);
            const l = middle(logo, 0.3);
            verify(l.b > 0.6 && l.r < 0.5, "a coloured logo is drawn in its own colours: " + l);
        }
        function test_b_coloured_icons_keep_their_colours() {
            wait(300);
            verify(!logo.oneColour, "a coloured logo keeps its colours");
            verify(!badge.oneColour, "a grey icon with a red badge keeps its red");
        }
        function test_d_a_wide_icon_keeps_its_shape() {
            tryVerify(() => wide.oneColour, 3000, "the wide white bar is one colour");
            const top_ = middle(wide, 0.5, 0.1), mid = middle(wide, 0.5, 0.5);
            verify(mid.r < 0.3, "its middle is drawn in Theme.text: " + mid);
            verify(top_.r > 0.8, "above it the bar's own shape leaves the bar's grey, not stretched: " + top_);
        }
        function test_e_a_drawn_checkerboard_falls_back() {
            tryCompare(checker, "sourceMissing", true, 3000, "the checkerboard is seen in its pixels");
            compare(checker.shown, "file://$work/any.png", "and any program's icon is chosen instead");
            // Drawn: the fallback's own blue-grey at the middle, not a blank
            // cell and not the checkerboard.
            tryVerify(() => {
                const c = middle(checker);
                return Math.abs(c.r - 120 / 255) < 0.08 && Math.abs(c.g - 120 / 255) < 0.08 && Math.abs(c.b - 200 / 255) < 0.08;
            }, 3000, "the fallback is drawn in its colours: " + middle(checker));
        }
        function test_f_a_picture_the_app_sent_is_never_replaced() {
            wait(300);
            verify(!sent.sourceMissing, "a picture sent by the app keeps its colours, whatever they are");
            compare(sent.shown, "file://$work/checker.png");
        }
        function test_c_a_missing_name_is_never_the_checkerboard() {
            compare(missing.shown, "file://$work/any.png", "before the entries are scanned: any program's icon");
            DesktopEntries.load();
            tryCompare(missing, "shown", "file://$work/entry.png", 2000, "once they are: the desktop entry's icon");
            compare(nothing.shown, "file://$work/any.png", "any program's icon");
        }
    }
}
QML
# On the software renderer (SIMURVAN_CLIENT_SOFTWARE=1: VMware, after a
# watchdog restart), where a shader effect draws nothing, and on the
# default one.
# At 100 % and at 200 %, where the canvas's backing store is twice as
# wide and tall as the canvas and a badge outside its top-left quarter
# must still keep the icon's colours.
for run in software:1 default:1 software:2 default:2; do
    backend=${run%%:*} scale=${run##*:}
    if [[ $backend == software ]]; then
        QT_SCALE_FACTOR=$scale QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_tray_icons.qml" >"$work/out" 2>&1
    else
        QT_SCALE_FACTOR=$scale QT_QPA_PLATFORM=offscreen "$RUNNER" -import "$work/imports" -input "$work/tst_tray_icons.qml" >"$work/out" 2>&1
    fi
    rc=$?
    echo "renderer: $backend, scale $scale"
    grep -E '^(PASS|FAIL!|Totals)|Loc:|Actual|Expected|rror' "$work/out"
    if ((rc != 0)); then
        echo "tray_icons_drawn_test: failed on the $backend renderer at scale $scale (exit $rc); its whole output:"
        cat "$work/out"
        exit 1
    fi
done
echo "tray icons drawn: passed"
