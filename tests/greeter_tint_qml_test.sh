#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0358: the login screen's tint, drawn by Qt itself (qmltestrunner on
# the offscreen platform, at scale 1 and 2). The Simurgh is the real
# Simurgh.qml with its SVG recoloured as text (Zafaran.js recolour), so:
#   - untinted, the mark is saffron, exactly as before; tinted, it is the
#     accent (within 2/255), and its light (the held bird) is the light
#   - the mark is drawn from the vector at the screen's own pixels: the
#     Image's sourceSize is its size times the pixel ratio, and the picture
#     Qt made is that size (never a smaller bitmap scaled up)
#   - its edges are smooth: along the outline there are partly covered
#     pixels (antialiasing), at both scales; the halo is hidden while
#     measuring, so only the mark's own edge counts (Greptile on #417)
#   - the field's dots and hairline wear the accent, the password shown
#     the light; the line's fade is the picture's when untinted
#   - a tinted cover scene says it is whole only once its halo is painted
#     (CoverGrab.qml waits for that before making the cover's pictures)
#
# Needs Qt 6's qmltestrunner with QtTest, QtQuick and the SVG image plugin
# (Arch: qt6-declarative qt6-svg). CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "greeter_tint_qml_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/greeter-tint.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

cat >"$work/tst_tint.qml" <<EOF
import QtQuick
import QtQuick.Window
import QtTest
import "file://$ROOT/shell/greeter"
import "file://$ROOT/shell/greeter/Zafaran.js" as Z

Item {
    id: screen
    width: 1280
    height: 800

    readonly property var layout: Z.layout(width, height)
    readonly property string record: '{"version":1,"accent":"#7AA2F7","light":"#E4ECFD"}\n'
    property string birdText: ""
    property string giltText: ""
    property bool saidGrab: false

    // grabImage() reads the window as drawn, over its clear colour (white
    // in qmltestrunner), never an item's own alpha: on white the first
    // "opaque" pixel was the window itself (#ffffff) and no edge was ever
    // partly covered (Arch CI on #417). On black a pixel is the mark's one
    // colour times its coverage, so the brightest pixel is the colour and
    // dimmer ones are the antialiased edge.
    Rectangle {
        anchors.fill: parent
        color: "#000000"
        z: -1
    }

    // How the window is read. QtQuickTest's grabImage(item) grabs the
    // window and crops it at the item's x, y, width and height times the
    // grabbed image's own ratio, which the offscreen grab leaves at 1 even
    // when the window draws at 2: so grabImage(screen) at scale 2 was the
    // window's top left quarter (1280x800 of 2560x1600), and no bird was
    // where it was read (Arch CI on #417). This frame is far larger than
    // any window, so its crop is always the whole grab, whatever ratio Qt
    // gives the image; where things are in it is then measured, not
    // assumed (the corner marks below).
    Item {
        id: grabFrame
        x: 0
        y: 0
        width: 100000
        height: 100000
        visible: false
    }
    // Two marks in the window's far corners, above everything, in colours
    // nothing else wears: a grab is read only once both are found where
    // the window's size times the grab's ratio puts them.
    Rectangle {
        id: markNear
        x: 0
        y: 0
        width: 8
        height: 8
        color: "#FF00FF"
        z: 100
    }
    Rectangle {
        id: markFar
        x: screen.width - 8
        y: screen.height - 8
        width: 8
        height: 8
        color: "#00FF00"
        z: 100
    }

    function readArt(name) {
        const x = new XMLHttpRequest();
        x.open("GET", "file://$ROOT/shell/greeter/art/" + name, false);
        x.send();
        return x.responseText;
    }

    // Side by side, so a grab of one never holds the other.
    Simurgh {
        id: plain
        x: 100
        y: screen.layout.y
        width: screen.layout.width
        height: screen.layout.height
        motion: 0
        breathing: false
        // The day's saffron bird alone, whatever the hour the test runs:
        // no dawn, dusk or night bird laid over it.
        wDay: 1
        wDawn: 0
        wDusk: 0
        wNight: 0
    }
    Loader {
        id: tintedLoader
        active: false
        x: screen.width / 2 + 100
        y: screen.layout.y
        width: screen.layout.width
        height: screen.layout.height
        sourceComponent: Simurgh {
            motion: 0
            breathing: false
            tint: Z.tint(screen.record)
            mark: Z.recolour(screen.birdText, Z.saffron, "#7AA2F7")
            giltMark: Z.recolour(screen.giltText, Z.gilt, "#E4ECFD")
        }
    }
    Hairline {
        id: field
        anchors.fill: parent
        layout: screen.layout
        motion: 0
        tint: Z.tint(screen.record)
        person: "saman"
    }
    Loader {
        id: coverLoader
        active: false
        // Unseen, as CoverGrab.qml holds its scenes (opacity 0): a grab of
        // the birds above must not hold the cover's night.
        opacity: 0
        width: screen.width
        height: screen.height
        sourceComponent: CoverScene {
            motion: 0
            progress: 1
            tint: Z.tint(screen.record)
            mark: Z.recolour(screen.birdText, Z.saffron, "#7AA2F7")
            giltMark: Z.recolour(screen.giltText, Z.gilt, "#E4ECFD")
        }
    }

    // The login screen's maker of the cover's pictures, tinted (CodeRabbit
    // on #417): it waits for the halo, says once, and its picture holds the
    // accent under its tinted name.
    property int madeCount: 0
    property bool madeOk: false
    property var madeFinals: []
    Loader {
        id: grabLoader
        active: false
        width: screen.width
        height: screen.height
        sourceComponent: CoverGrab {
            dir: "$work"
            screenWidth: screen.width
            screenHeight: screen.height
            ratio: Screen.devicePixelRatio
            motion: 0
            tint: Z.tint(screen.record)
            mark: Z.recolour(screen.birdText, Z.saffron, "#7AA2F7")
            giltMark: Z.recolour(screen.giltText, Z.gilt, "#E4ECFD")
            onMade: (ok, parts, finals) => {
                screen.madeCount += 1;
                screen.madeOk = ok;
                screen.madeFinals = parts;
            }
        }
    }
    Image {
        id: madePicture
        visible: false
        cache: false
    }

    TestCase {
        name: "GreeterTint"
        when: windowShown

        function find(item, name) {
            if (item.objectName === name)
                return item;
            for (const c of item.children) {
                const f = find(c, name);
                if (f)
                    return f;
            }
            return null;
        }
        function near(c, hex) {
            const v = parseInt(String(hex).slice(1), 16);
            const want = { r: (v >> 16 & 255) / 255, g: (v >> 8 & 255) / 255, b: (v & 255) / 255 };
            return Math.abs(c.r - want.r) <= 2 / 255 && Math.abs(c.g - want.g) <= 2 / 255 && Math.abs(c.b - want.b) <= 2 / 255;
        }
        function sum(c) {
            return c.r + c.g + c.b;
        }
        // What is drawn where an item is, read from one grab of the whole
        // window (grabFrame). grabImage(item) crops at the item's x and y in
        // its parent, not in the window, so a grab of a mark (at 0, 0 in its
        // bird) read the window's top left corner (Arch CI on #417). Here
        // the grab's ratio is its width over the window's; it must be the
        // same both ways, the corner marks must be where it says, and the
        // item's place, mapped into the window, must lie inside it, or the
        // test fails by name instead of reading the wrong pixels.
        function shot(item) {
            const g = grabImage(grabFrame);
            const k = g.width / screen.width;
            // Said once per run, before any check, so a grab of the wrong
            // size or ratio shows in the log even when it fails.
            if (!screen.saidGrab) {
                screen.saidGrab = true;
                console.log("grab " + g.width + "x" + g.height + " of a " + screen.width + "x" + screen.height + " window, drawn at " + k + ", screen ratio " + Screen.devicePixelRatio);
            }
            verify(k > 0 && Math.abs(g.height - screen.height * k) <= 1,
                   "the grab is the whole window: " + g.width + "x" + g.height + " for " + screen.width + "x" + screen.height);
            for (const m of [markNear, markFar]) {
                const c = g.pixel(Math.floor((m.x + m.width / 2) * k), Math.floor((m.y + m.height / 2) * k));
                verify(near(c, String(m.color)), "the corner mark at " + m.x + "," + m.y + " is where the grab's ratio " + k + " puts it: " + c);
            }
            const p = item.mapToItem(null, 0, 0);
            const r = {
                g: g,
                k: k,
                x0: Math.floor(p.x * k),
                y0: Math.floor(p.y * k),
                x1: Math.ceil((p.x + item.width) * k),
                y1: Math.ceil((p.y + item.height) * k)
            };
            verify(r.x0 >= 0 && r.y0 >= 0 && r.x1 <= g.width && r.y1 <= g.height && r.x1 > r.x0 && r.y1 > r.y0,
                   "the item lies inside the grab: " + r.x0 + "," + r.y0 + " to " + r.x1 + "," + r.y1 + " in " + g.width + "x" + g.height);
            return r;
        }
        // The colour of a wholly covered pixel of what is drawn at an
        // Image, on the black backdrop: the brightest one (an edge pixel is
        // that colour times its coverage, never brighter); null when
        // nothing is drawn there.
        function opaque(img) {
            const s = shot(img);
            let best = null;
            for (let y = s.y0; y < s.y1; y += 2)
                for (let x = s.x0; x < s.x1; x += 2) {
                    const c = s.g.pixel(x, y);
                    if (sum(c) > 3 / 255 && (best === null || sum(c) > sum(best)))
                        best = c;
                }
            return best;
        }
        // Partly covered pixels on the outline (antialiased edges): on
        // black, pixels between none and all of the full colour.
        function soft(img) {
            const s = shot(img);
            const full = opaque(img);
            let partial = 0, solid = 0;
            if (full === null)
                return { partial: 0, solid: 0 };
            const top = sum(full);
            for (let y = s.y0; y < s.y1; y += 1)
                for (let x = s.x0; x < s.x1; x += 3) {
                    const k = sum(s.g.pixel(x, y)) / top;
                    if (k > 0.02 && k < 0.98)
                        partial++;
                    else if (k >= 0.98)
                        solid++;
                }
            return { partial: partial, solid: solid };
        }

        function initTestCase() {
            screen.birdText = screen.readArt("simurgh.svg");
            screen.giltText = screen.readArt("gilt.svg");
            verify(screen.birdText.indexOf('fill="#D9B66C"') > 0, "the bird's SVG has its one saffron fill");
            tintedLoader.active = true;
            coverLoader.active = true;
        }

        function test_1_untinted_is_saffron() {
            const m = find(plain, "mark");
            verify(m !== null, "the mark's Image");
            tryCompare(m, "status", Image.Ready);
            compare(String(m.source).slice(-15), "art/simurgh.svg");
            const c = opaque(m);
            verify(c !== null && near(c, Z.saffron), "saffron: " + c);
        }

        function test_2_tinted_is_the_accent_from_the_vector() {
            const b = tintedLoader.item;
            const m = find(b, "mark");
            tryCompare(m, "status", Image.Ready);
            verify(String(m.source).indexOf("data:image/svg+xml;base64,") === 0, "an SVG, recoloured");
            const c = opaque(m);
            verify(c !== null && near(c, "#7AA2F7"), "the accent: " + c);
        }

        function test_3_drawn_at_the_screens_own_pixels() {
            const dpr = Screen.devicePixelRatio;
            // The window itself draws at the screen's ratio, so the pixels
            // read below are HiDPI ones: a screen that says 2 while its
            // window draws at 1 (the offscreen platform's own dpr setting)
            // proved nothing about HiDPI (Arch CI on #417).
            compare(shot(plain).k, dpr, "the window draws at the screen's ratio");
            for (const b of [plain, tintedLoader.item]) {
                const m = find(b, "mark");
                compare(m.sourceSize.width, Math.ceil(b.width * dpr), "sourceSize is the width times the ratio (" + dpr + ")");
                compare(m.sourceSize.height, Math.ceil(b.height * dpr));
                // The picture Qt made from the vector is that size.
                verify(Math.abs(m.implicitWidth - m.sourceSize.width) <= 1, "rendered at " + m.implicitWidth + " for " + m.sourceSize.width);
            }
        }

        function test_4_edges_are_smooth() {
            // The halo is a blur behind the mark: its dim pixels would count
            // as partly covered ones even where the vector's edge is hard
            // (Greptile on #417), so measure the mark alone.
            const b = tintedLoader.item;
            const halo = find(b, "halo");
            verify(halo !== null, "the halo");
            halo.visible = false;
            wait(100);
            const s = soft(find(b, "mark"));
            halo.visible = true;
            verify(s.solid > 0, "the bird is drawn");
            verify(s.partial > s.solid * 0.02, "antialiased outline: " + s.partial + " partial, " + s.solid + " solid");
        }

        function test_5_held_is_the_light() {
            const b = tintedLoader.item;
            b.held = true;
            const g = find(b, "giltMark");
            tryCompare(g, "status", Image.Ready);
            tryCompare(g, "opacity", 1);
            const c = opaque(g);
            verify(c !== null && near(c, "#E4ECFD"), "the light: " + c);
            b.held = false;
        }

        function test_6_field_wears_the_accent() {
            const dot = find(field, "dot");
            verify(dot !== null);
            verify(near(dot.color, "#7AA2F7"), "dots in the accent: " + dot.color);
            const line = find(field, "line");
            verify(line !== null);
            let tintedLine = null;
            for (const c of line.children)
                if (c.tinted !== undefined)
                    tintedLine = c;
            verify(tintedLine !== null && tintedLine.tinted, "the hairline drawn in the accent");
        }

        function test_8_tinted_capture_through_covergrab() {
            grabLoader.active = true;
            tryCompare(screen, "madeCount", 1, 8000);
            verify(screen.madeOk, "both pictures written");
            verify(grabLoader.item.ready, "made only once both scenes were whole");
            verify(String(screen.madeFinals[0]).indexOf("-7AA2F7.ppm") > 0, "named for its tint: " + screen.madeFinals[0]);
            wait(300);
            compare(screen.madeCount, 1, "said once");
            madePicture.source = "file://" + screen.madeFinals[0];
            tryCompare(madePicture, "status", Image.Ready);
            const l = screen.layout;
            let accent = 0;
            const dpr = Screen.devicePixelRatio;
            // The picture itself: the cover's bird is held (CoverScene), so
            // it wears the tint's light over its accent mark (Greptile on
            // #417): the bird's box holds the light, never the gilt.
            const probe = Qt.createQmlObject('import QtQuick; Image { visible: true; cache: false }', screen);
            probe.source = madePicture.source;
            probe.width = screen.width;
            probe.height = screen.height;
            probe.z = 10;
            tryCompare(probe, "status", Image.Ready);
            // The bird's box, read where it is in the window's pixels.
            const box = Qt.createQmlObject('import QtQuick; Item {}', screen);
            box.x = l.x;
            box.y = l.y;
            box.width = l.width;
            box.height = l.height;
            const s = shot(box);
            box.destroy();
            for (let y = s.y0; y < s.y1; y += 4)
                for (let x = s.x0; x < s.x1; x += 4)
                    if (near(s.g.pixel(x, y), "#E4ECFD"))
                        accent++;
            probe.destroy();
            verify(accent > 20, "the cover's picture holds the tinted bird, held in its light (" + accent + " samples, ratio " + dpr + ")");
            grabLoader.active = false;
        }

        function test_7_cover_waits_for_its_halo() {
            const scene = coverLoader.item;
            verify(scene !== null);
            tryCompare(scene, "ready", true, 5000);
        }
    }
}
EOF

# Each run on an offscreen screen that holds the whole window. The second
# run is at QT_SCALE_FACTOR=2, which makes the window itself draw at ratio
# 2 (2560x1600 pixels for its 1280x800). The offscreen platform's own
# "dpr" screen setting is not used: the screen then says 2 while its window
# still draws at 1, so nothing would be HiDPI (Arch CI on #417).
cat >"$work/screen1.json" <<'J'
{ "screens": [ { "name": "one", "x": 0, "y": 0, "width": 1280, "height": 800, "logicalDpi": 96, "dpr": 1.0 } ] }
J
cat >"$work/screen2.json" <<'J'
{ "screens": [ { "name": "two", "x": 0, "y": 0, "width": 2560, "height": 1600, "logicalDpi": 96, "dpr": 1.0 } ] }
J
out=$(QT_QPA_PLATFORM="offscreen:configfile=$work/screen1.json" QT_FORCE_STDERR_LOGGING=1 QML_XHR_ALLOW_FILE_READ=1 "$RUNNER" -input "$work/tst_tint.qml" 2>&1)
rc=$?
printf '%s\n' "$out"
out2=$(QT_QPA_PLATFORM="offscreen:configfile=$work/screen2.json" QT_SCALE_FACTOR=2 QT_FORCE_STDERR_LOGGING=1 QML_XHR_ALLOW_FILE_READ=1 "$RUNNER" -input "$work/tst_tint.qml" 2>&1)
rc2=$?
printf '%s\n' "$out2"
fail=$(grep -c '^FAIL!  :' <<<"$out$out2")
pass=$(grep -c '^PASS   :' <<<"$out$out2")
# The second run's window draws at ratio 2, or it proves nothing about
# HiDPI; the first at 1.
if ! grep -q 'window, drawn at 1, screen ratio 1$' <<<"$out"; then
    echo "FAIL!  : the first run's window does not draw at ratio 1"
    fail=$((fail + 1))
fi
if ! grep -q 'window, drawn at 2, screen ratio 2$' <<<"$out2"; then
    echo "FAIL!  : the second run's window does not draw at ratio 2"
    fail=$((fail + 1))
fi
echo "greeter_tint_qml: $pass passed, $fail failed (qmltestrunner exit $rc at scale 1, $rc2 at scale 2)"
((rc == 0 && rc2 == 0 && fail == 0 && pass >= 20))
