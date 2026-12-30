#!/usr/bin/env bash
# simurvan:lane arch
# The login screen's light of the hour (ADR 0082, shell/greeter/Simurgh.qml
# `light`, Zafaran.js `hours`) drawn by Qt itself: qmltestrunner on the
# offscreen platform with Qt Quick's software renderer (no compositor, no
# GPU) draws the bird and its field over the night and takes its pictures
# (TestCase.grabImage), at 1024x768, 1920x1080 and 2560x1600.
#
#   - with no light (the first frame, the cover) the picture is the boot
#     screen's saffron bird, and none of the hours' images is loaded;
#   - each hour (dawn, day, dusk, night) colours the bird's body exactly as
#     the palette says and its halo in the hour's colour and strength;
#     nothing outside the halo changes (the night, the field);
#   - a mix of two hours (17:00, day to dusk) is their mix;
#   - held (a good password, the cover), every hour is the same picture as
#     the held bird with no light (ADR 0079: one cover picture);
#   - the light moves from the boot screen's colour over Z.lightMs, never a
#     jump; with motion reduced it is there at once.
#
#   tests/login_light_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative, qt6-svg; apt: qt6-declarative-dev-tools,
# qml6-module-qttest, qml6-module-qtquick, libqt6svg6). CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "login_light_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/login-light.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

total_pass=0
total_fail=0
rc_all=0
for size in 1024x768 1920x1080 2560x1600; do
    W=${size%x*} H=${size#*x}
    cat >"$work/tst_light_$size.qml" <<EOF
import QtQuick
import QtTest
import "file://$ROOT/shell/greeter"
import "file://$ROOT/shell/greeter/Zafaran.js" as Z

Rectangle {
    id: screen
    width: $W
    height: $H
    color: Z.night
    readonly property var lay: Z.layout(width, height)

    Simurgh {
        id: bird
        x: screen.lay.x
        y: screen.lay.y
        width: screen.lay.width
        height: screen.lay.height
        motion: 0
        breathing: false
    }
    Hairline {
        id: field
        anchors.fill: parent
        layout: screen.lay
        motion: 0
        focus: true
    }

    TestCase {
        name: "LoginLight_$size"
        when: windowShown

        // The boot screen's picture (no light), taken by the first test,
        // and its halo alone (the bird's body hidden).
        property var boot: null
        property var bootHalo: null

        function all(item, out) {
            for (const c of item.children) {
                out.push(c);
                all(c, out);
            }
            return out;
        }
        // Every image of the bird with a source, and whether any of the
        // hours' images has one.
        function sources() {
            return all(bird, []).filter(c => c.source !== undefined && String(c.source) !== "").map(c => String(c.source));
        }
        function hourImages() {
            return sources().filter(s => /simurgh-|halo-(dawn|dusk|night)/.test(s));
        }
        // Wait until every image of the bird is drawn (the hours' load off
        // the first frame's way).
        function ready() {
            wait(40);
            tryVerify(() => all(bird, []).every(c => c.status === undefined || String(c.source) === "" || c.status === Image.Ready), 5000, "the bird's images load");
            wait(60);
        }
        function hex(h) {
            const c = Qt.color(h);
            return [Math.round(c.r * 255), Math.round(c.g * 255), Math.round(c.b * 255)];
        }
        function px(img, x, y) {
            return [img.red(x, y), img.green(x, y), img.blue(x, y)];
        }
        // The bird's body: pixels inside the bird that the boot picture
        // draws saffron (its fill, not an edge).
        function body(img) {
            const l = screen.lay, s = hex(Z.saffron), out = [];
            for (let y = l.y; y < l.y + l.height; y += 3)
                for (let x = l.x; x < l.x + l.width; x += 3) {
                    const p = px(img, x, y);
                    if (Math.abs(p[0] - s[0]) <= 1 && Math.abs(p[1] - s[1]) <= 1 && Math.abs(p[2] - s[2]) <= 1)
                        out.push([x, y]);
                }
            return out;
        }
        // The bird's body (its saffron and gilt), hidden to see the
        // halo alone.
        function bodyItem() {
            return all(bird, []).find(c => c.source !== undefined && String(c.source).endsWith("art/simurgh.svg")).parent;
        }
        function haloShot() {
            bodyItem().visible = false;
            wait(40);
            const img = grabImage(screen);
            bodyItem().visible = true;
            return img;
        }
        // The halo alone (a picture from haloShot): where it lifts the
        // night by at least 12 in red.
        function ring(img) {
            const l = screen.lay, n = hex(Z.night), out = [];
            const pad = Math.ceil(192 * l.width / 747);
            for (let y = Math.max(0, l.y - pad); y < Math.min(screen.height, l.y + l.height + pad); y += 3)
                for (let x = Math.max(0, l.x - pad); x < Math.min(screen.width, l.x + l.width + pad); x += 3) {
                    // Not the field (under the bird).
                    if (y > screen.lay.dotY - 2 * screen.lay.dot)
                        continue;
                    if (img.red(x, y) - n[0] >= 12)
                        out.push([x, y]);
                }
            return out;
        }
        // Share of the points whose colour in img is within tol of want(point).
        function share(img, points, want, tol) {
            let ok = 0;
            for (const p of points) {
                const c = px(img, p[0], p[1]), w = want(p);
                if (Math.abs(c[0] - w[0]) <= tol && Math.abs(c[1] - w[1]) <= tol && Math.abs(c[2] - w[2]) <= tol)
                    ok++;
            }
            return points.length ? ok / points.length : 0;
        }
        // The halo's colour of light l at a point, from the boot picture's
        // (saffron at Z.bootGlow): its alpha there, times the light's
        // strength and gain, in each hour's halo colour mixed by weight.
        function haloOf(l, p) {
            const n = hex(Z.night), s = hex(Z.saffron), b = px(bootHalo, p[0], p[1]);
            const a = (b[0] - n[0]) / (s[0] - n[0]) / Z.bootGlow;
            const g = Math.min(1, l.glow * Z.haloGain(l));
            const out = [0, 0, 0];
            for (const name of Z.hourNames) {
                if (!l[name])
                    continue;
                const h = hex(Z.hours[name].halo);
                for (let k = 0; k < 3; k++)
                    out[k] += l[name] * h[k];
            }
            return out.map((c, k) => n[k] + a * g * (c - n[k]));
        }
        // Pixels that differ by more than tol anywhere outside the halo.
        function outsideHalo(a, b, tol) {
            const l = screen.lay, pad = Math.ceil(192 * l.width / 747) + 2;
            let n = 0;
            for (let y = 0; y < screen.height; y += 4)
                for (let x = 0; x < screen.width; x += 4) {
                    if (x >= l.x - pad && x < l.x + l.width + pad && y >= l.y - pad && y < l.y + l.height + pad)
                        continue;
                    const p = px(a, x, y), q = px(b, x, y);
                    if (Math.abs(p[0] - q[0]) > tol || Math.abs(p[1] - q[1]) > tol || Math.abs(p[2] - q[2]) > tol)
                        n++;
                }
            return n;
        }
        function differ(a, b, tol) {
            let n = 0;
            for (let y = 0; y < screen.height; y += 2)
                for (let x = 0; x < screen.width; x += 2) {
                    const p = px(a, x, y), q = px(b, x, y);
                    if (Math.abs(p[0] - q[0]) > tol || Math.abs(p[1] - q[1]) > tol || Math.abs(p[2] - q[2]) > tol)
                        n++;
                }
            return n;
        }
        function only(name) {
            const w = {};
            w[name] = 1;
            return Z.mixLight(w);
        }

        function init() {
            verify(bird.light !== undefined, "0082: the bird takes a light (Simurgh.light)");
            bird.motion = 0;
            bird.held = false;
            bird.light = null;
            ready();
        }

        function test_1_no_light_is_the_boot_screens_bird() {
            compare(hourImages().length, 0, "0082: no hour's image is loaded without a light (the first frame, the cover)");
            boot = grabImage(screen);
            const pts = body(boot);
            verify(pts.length > 200, "the boot picture's saffron body is found (" + pts.length + " points)");
            bootHalo = haloShot();
            verify(ring(bootHalo).length > 200, "and its halo (" + ring(bootHalo).length + " points)");
            const z = Z.bootLight();
            verify(z.day === 1 && z.glow === Z.bootGlow && Z.bootGlow === 0.6, "0082: no light is the boot screen's: saffron, its halo at 0.6");
        }

        function test_2_each_hour_colours_the_bird_and_its_halo() {
            verify(boot !== null);
            const pts = body(boot), halo = ring(bootHalo);
            for (const name of ["dawn", "day", "dusk", "night"]) {
                const l = only(name);
                bird.light = l;
                ready();
                const img = grabImage(screen);
                const want = hex(Z.hours[name].bird);
                const b = share(img, pts, p => want, 2);
                verify(b >= 0.99, "0082: " + name + ": the bird's body is " + Z.hours[name].bird + " (" + (100 * b).toFixed(1) + " %)");
                const h = share(haloShot(), halo, p => haloOf(l, p), 4);
                verify(h >= 0.9, "0082: " + name + ": its halo is " + Z.hours[name].halo + " at " + Z.hours[name].glow + " (" + (100 * h).toFixed(1) + " % of " + halo.length + ")");
                compare(outsideHalo(img, boot, 0), 0, "0082: " + name + ": nothing else on the screen changes (the night, the field)");
                if (name !== "day")
                    verify(hourImages().length === 2, "0082: " + name + ": its bird and its halo are loaded, nothing more (" + hourImages() + ")");
                else
                    compare(hourImages().length, 0, "0082: day is the saffron bird itself");
            }
        }

        function test_3_a_mix_of_two_hours_is_their_mix() {
            const l = Z.hourLight(17 * 60);
            verify(Math.abs(l.day - 0.5) < 1e-9 && Math.abs(l.dusk - 0.5) < 1e-9, "17:00 is half day, half dusk");
            bird.light = l;
            ready();
            const img = grabImage(screen);
            const s = hex(Z.saffron), d = hex(Z.hours.dusk.bird);
            const mid = [0, 1, 2].map(k => (s[k] + d[k]) / 2);
            const b = share(img, body(boot), p => mid, 2);
            verify(b >= 0.99, "0082: the body is the mix of saffron and dusk (" + (100 * b).toFixed(1) + " %)");
            const h = share(haloShot(), ring(bootHalo), p => haloOf(l, p), 5);
            verify(h >= 0.85, "0082: the halo is the mix, as strong as either (" + (100 * h).toFixed(1) + " %)");
            // 05:00, night to dawn: the saffron bird beneath must not show.
            const e = Z.hourLight(5 * 60);
            verify(Math.abs(e.night - 0.5) < 1e-9 && Math.abs(e.dawn - 0.5) < 1e-9 && e.day === 0, "05:00 is half night, half dawn");
            bird.light = e;
            ready();
            const n = hex(Z.hours.night.bird), w = hex(Z.hours.dawn.bird);
            const nw = [0, 1, 2].map(k => (n[k] + w[k]) / 2);
            const b2 = share(grabImage(screen), body(boot), p => nw, 2);
            verify(b2 >= 0.99, "0082: the body is the mix of night and dawn, no saffron beneath (" + (100 * b2).toFixed(1) + " %)");
        }

        function test_4_held_is_the_same_picture_at_every_hour() {
            bird.held = true;
            bird.light = null;
            ready();
            const ref = grabImage(screen);
            for (const m of [0, 6 * 60, 12 * 60, 17 * 60, 18 * 60, 19.75 * 60]) {
                bird.light = Z.hourLight(m);
                ready();
                compare(differ(grabImage(screen), ref, 0), 0, "0082/0079: held, the hour " + m + " is the cover's picture, pixel for pixel");
                compare(hourImages().length, 0, "0082: held, no hour's image is kept");
            }
        }

        function test_5_the_light_moves_slowly_from_the_boot_screens() {
            bird.motion = 160;
            const pts = body(boot);
            const s = hex(Z.saffron), d = hex(Z.hours.dusk.bird);
            bird.light = only("dusk");
            wait(250);
            const early = share(grabImage(screen), pts, p => s, 6);
            verify(early >= 0.99, "0082: a quarter of a second in, the bird is still the boot screen's saffron (" + (100 * early).toFixed(1) + " %)");
            wait(Z.lightMs / 2 - 250);
            const half = grabImage(screen);
            const midway = share(half, pts, p => s, 6) < 0.5 && share(half, pts, p => d, 6) < 0.5;
            verify(midway, "0082: half way, between the two");
            wait(Z.lightMs / 2 + 600);
            ready();
            const late = share(grabImage(screen), pts, p => d, 2);
            verify(late >= 0.99, "0082: after Z.lightMs, dusk (" + (100 * late).toFixed(1) + " %)");
            verify(Z.lightMs >= 4000, "0082: slower than the bird's breath");
        }

        function test_6_with_motion_reduced_the_light_is_there_at_once() {
            bird.motion = 0;
            bird.light = only("night");
            compare(bird.wNight, 1, "0082: with motion reduced, no drift: the light is set at once");
            ready();
            const want = hex(Z.hours.night.bird);
            const b = share(grabImage(screen), body(boot), p => want, 2);
            verify(b >= 0.99, "0082: ... and drawn (" + (100 * b).toFixed(1) + " %)");
        }
    }
}
EOF
    out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 "$RUNNER" -input "$work/tst_light_$size.qml" 2>&1)
    rc=$?
    printf '%s\n' "$out"
    pass=$(grep -c '^PASS   :' <<<"$out")
    fail=$(grep -c '^FAIL!  :' <<<"$out")
    echo "login_light $size: $pass passed, $fail failed (qmltestrunner exit $rc)"
    total_pass=$((total_pass + pass))
    total_fail=$((total_fail + fail))
    # initTestCase and cleanupTestCase are counted by Qt too: 6 tests + 2.
    ((rc == 0 && fail == 0 && pass >= 8)) || rc_all=1
done
echo "login_light: $total_pass passed, $total_fail failed"
exit "$rc_all"
