#!/usr/bin/env bash
# simurvan:lane arch
# The desktop's picture changes by a plain crossfade (ADR 0404), driven in
# the real shell/bar/WallpaperPicture.qml with real pictures decoded:
#  - a new picture fades in over the one shown only once it is decoded:
#    no frame, drawn and read back, ever shows the colour under them, nor
#    the old picture once the new one is whole;
#  - the old picture is let go after the fade (one picture held);
#  - a picture asked for while another decodes takes its place; one asked
#    for during a fade ends it first; going back to the picture shown
#    drops the one decoding;
#  - no picture, or one that cannot be read, fades to the colour (never
#    a stale picture);
#  - every picture is decoded at the size drawn, and a new size decodes it
#    again at that size with no frame of the colour;
#  - nothing before the desktop may be drawn (live); reduced motion, or
#    nothing drawn here, changes at once.
#
#   tests/wallpaper_crossfade_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "wallpaper_crossfade_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/wallpaper-fade.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

mkdir -p "$work/imports/qs/services" "$work/bar" "$work/pictures"
cp "$ROOT/shell/bar/WallpaperPicture.qml" "$work/bar/"
cat >"$work/imports/qs/services/qmldir" <<'EOF'
module qs.services
singleton Theme 1.0 Theme.qml
EOF
cat >"$work/imports/qs/services/Theme.qml" <<'EOF'
pragma Singleton
import QtQuick
QtObject { property bool reducedMotion: false }
EOF

# Pictures of one colour each, larger than the screen drawn (as a 4K
# picture is), so decoding takes a while and each is scaled to the size.
python3 - "$work/pictures" <<'PY'
import struct, sys, zlib
def png(path, rgb, w=1200, h=800):
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))
    def chunk(t, d):
        return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))
for name, rgb in [("red", (220, 30, 30)), ("blue", (30, 30, 220)), ("white", (240, 240, 240))]:
    png(f"{sys.argv[1]}/{name}.png", rgb)
open(f"{sys.argv[1]}/broken.jpg", "wb").write(b"not a picture")
PY

cat >"$work/tst_wallpaper_fade.qml" <<EOF
import QtQuick
import QtTest
import qs.services
import "file://$work/bar"

Item {
    id: host
    width: 320
    height: 180
    readonly property string pics: "$work/pictures/"
    // The theme's colour under the picture: green, which no picture is.
    Rectangle { anchors.fill: parent; color: "#00ff00" }
    WallpaperPicture {
        id: pic
        anchors.fill: parent
    }

    TestCase {
        name: "WallpaperCrossfade"
        when: windowShown

        function kids() { return pic.children.filter(c => c.sourceSize !== undefined); }
        function held() { return kids().filter(c => c.path !== "").length; }
        function px() {
            const img = grabImage(host);
            return img.pixel(host.width / 2, host.height / 2);
        }
        function isGreen(c) { return c.g > 0.5 && c.r < 0.4 && c.b < 0.4; }
        // Every frame until the picture named is wholly shown, each read
        // back from the screen: never the colour under it, never a frame
        // that is neither picture; bounded by frames, never by the clock.
        function watch(from, to, what) {
            let frames = 0;
            while (pic.showing !== pic.wanted || pic.wanted !== to) {
                const c = px();
                verify(!isGreen(c), what + ": frame " + frames + " shows the colour under the pictures (" + c + ")");
                if (from !== "" && pic.showing === "")
                    verify(c.r > 0.3 || c.b > 0.3, what + ": frame " + frames + " is neither picture (" + c + ")");
                waitForRendering(host);
                wait(0);
                verify(++frames < 600, what + ": the picture came in 600 frames");
            }
        }
        function reset() {
            Theme.reducedMotion = false;
            pic.live = true;
            pic.picture = host.pics + "red.png";
            tryCompare(pic, "showing", host.pics + "red.png", 5000);
        }

        function test_1_a_change_crossfades_with_no_frame_of_the_colour() {
            reset();
            compare(held(), 1, "one picture held once it is shown");
            const c0 = px();
            verify(c0.r > 0.8 && c0.b < 0.2, "red is on the screen");
            pic.picture = host.pics + "blue.png";
            compare(pic.showing, host.pics + "red.png", "the old picture stays, whole, while the new one decodes");
            const c1 = px();
            verify(c1.r > 0.8 && c1.b < 0.2, "and it is what is on the screen");
            watch("red", host.pics + "blue.png", "red to blue");
            const c2 = px();
            verify(c2.b > 0.8 && c2.r < 0.2, "blue, whole, with nothing of red left");
            tryCompare(pic, "showing", host.pics + "blue.png");
            compare(held(), 1, "the old picture is let go after the fade");
        }

        function test_2_a_picture_asked_for_while_another_decodes_takes_its_place() {
            reset();
            pic.picture = host.pics + "blue.png";
            pic.picture = host.pics + "white.png";
            watch("red", host.pics + "white.png", "red to white, blue skipped");
            const c = px();
            verify(c.r > 0.9 && c.g > 0.9 && c.b > 0.9, "white, never blue");
            compare(held(), 1);
            // Back to the picture shown while another decodes: it stays.
            pic.picture = host.pics + "red.png";
            pic.picture = host.pics + "white.png";
            compare(pic.showing, host.pics + "white.png", "back to the picture shown: nothing changes");
            tryCompare(pic, "showing", host.pics + "white.png");
            compare(held(), 1, "and the one decoding is dropped");
        }

        function test_3_a_change_during_a_fade_ends_it_first() {
            reset();
            pic.picture = host.pics + "blue.png";
            tryVerify(() => kids().some(k => k.path === host.pics + "blue.png" && k.status === Image.Ready), 5000);
            pic.picture = host.pics + "white.png";
            watch("blue", host.pics + "white.png", "a fade cut short");
            compare(held(), 1);
        }

        function test_4_no_picture_or_one_that_cannot_be_read_fades_to_the_colour() {
            reset();
            pic.picture = "";
            tryVerify(() => isGreen(px()) && held() === 0, 5000, "no picture: the colour, nothing held");
            reset();
            pic.picture = host.pics + "broken.jpg";
            tryVerify(() => isGreen(px()) && held() === 0, 5000, "a picture that cannot be read: the colour, never the old picture");
            compare(pic.showing, "");
            pic.picture = host.pics + "missing.png";
            tryVerify(() => held() === 0, 5000, "a picture that is not there: nothing held");
        }

        function test_5_decoded_at_the_size_drawn_and_again_at_a_new_one() {
            reset();
            const shown = () => kids().find(k => k.path === pic.showing);
            compare(shown().sourceSize.width, 320, "decoded at the width drawn, not the picture's 1200");
            compare(shown().sourceSize.height, 180);
            host.width = 400;
            host.height = 240;
            watch("red", host.pics + "red.png", "a new size");
            tryVerify(() => pic.showing !== "" && shown().sourceSize.width === 400 && shown().sourceSize.height === 240, 5000, "decoded again at the new size");
            compare(held(), 1);
            host.width = 320;
            host.height = 180;
            tryVerify(() => pic.showing !== "" && shown().sourceSize.width === 320, 5000);
        }

        function test_6_nothing_before_the_desktop_may_be_drawn() {
            reset();
            pic.live = false;
            tryVerify(() => isGreen(px()) && held() === 0, 5000, "not live: nothing shown or held");
            pic.picture = host.pics + "blue.png";
            waitForRendering(host);
            compare(held(), 0, "nothing decoded before it may be drawn");
            pic.live = true;
            tryCompare(pic, "showing", host.pics + "blue.png", 5000, "shown once it may be");
        }

        function test_7_reduced_motion_or_nothing_drawn_changes_at_once() {
            reset();
            Theme.reducedMotion = true;
            pic.picture = host.pics + "blue.png";
            tryVerify(() => kids().some(k => k.path === host.pics + "blue.png" && k.status === Image.Ready), 5000);
            compare(pic.showing, host.pics + "blue.png", "reduced motion: whole the moment it is decoded");
            compare(held(), 1);
            Theme.reducedMotion = false;
            pic.visible = false;
            pic.picture = host.pics + "white.png";
            tryVerify(() => kids().some(k => k.path === host.pics + "white.png" && k.status === Image.Ready), 5000);
            compare(pic.showing, host.pics + "white.png", "covered: whole the moment it is decoded, no fade left to land later");
            compare(held(), 1);
            pic.visible = true;
        }
    }
}
EOF
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software "$RUNNER" -import "$work/imports" -input "$work/tst_wallpaper_fade.qml" >"$work/out" 2>&1
rc=$?
grep -E '^(PASS|FAIL!|QWARN|Totals)|Loc:|Actual|Expected|error|Error|[Ww]arning' "$work/out"
if ((rc != 0)); then
    echo "wallpaper_crossfade_test: failed (qmltestrunner exit $rc); its whole output:"
    cat "$work/out"
    exit 1
fi
echo "wallpaper crossfade: passed"
