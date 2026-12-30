#!/usr/bin/env bash
# simurvan:lane arch
# The login screen's password field as a row of dots (ADR 0179,
# shell/greeter/Hairline.qml) drawn by Qt itself: qmltestrunner on the
# offscreen platform with Qt Quick's software renderer (no compositor, no
# GPU) loads the field over the night with the Simurgh, types into it and
# takes its pictures (TestCase.grabImage), at 1024x768, 1920x1080 and
# 2560x1600.
#
#   - one dot for each character, as every login screen people know draws
#     them, centred, all one size on one row, up to as many as the line
#     holds; the line one length, typed or not;
#   - the row stands well clear of the Simurgh: more than 0.3 of the bird's
#     height of night between them, every dot whole on the screen, over
#     the line;
#   - a key makes no image and no item: the field holds as many after 40
#     keys as before the first;
#   - no light crosses the bird and nothing glints on the line: typing,
#     with motion on, changes no pixel of the bird and none off the dots'
#     row; the Simurgh has no glint and no shiver to call;
#   - a wrong password: the field empty, no dots, the line ember until the
#     next key, the bird still, nothing shed;
#   - Tab: the dots give way to the password in gilt over about 120 ms, and
#     it is hidden again at once;
#   - Caps Lock or another layout: a small gilt word under the line (1.35
#     dots tall, 1.2 dots under it), only then.
#
#   tests/login_dots_test.sh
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
[[ -n $RUNNER ]] || { echo "login_dots_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/login-dots.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

total_pass=0
total_fail=0
rc_all=0
for size in 1024x768 1920x1080 2560x1600; do
    W=${size%x*} H=${size#*x}
    cat >"$work/tst_dots_$size.qml" <<EOF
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
        name: "LoginDots_$size"
        when: windowShown

        function all(item, out) {
            for (const c of item.children) {
                out.push(c);
                all(c, out);
            }
            return out;
        }
        function named(n) {
            for (const c of all(field, []))
                if (c.objectName === n)
                    return c;
            return null;
        }
        function dots() {
            return all(field, []).filter(c => c.objectName === "dot");
        }
        function shown() {
            return dots().filter(d => d.opacity > 0 && d.visible);
        }
        function input() {
            for (const c of field.children)
                if (c.echoMode !== undefined)
                    return c;
            return null;
        }
        function type(text) {
            for (const ch of text)
                keyClick(ch);
        }
        function settle() {
            wait(30);
        }
        // The field's band: from the bird's foot to well under the line.
        function band() {
            const l = screen.lay;
            return { x0: Math.floor(screen.width / 2 - l.lineMax / 2) - 4, x1: Math.ceil(screen.width / 2 + l.lineMax / 2) + 4,
                     y0: l.y + l.height + 1, y1: Math.min(screen.height - 1, l.lineY + 4 * l.dot) };
        }
        // The bird's box, with a margin.
        function birdBox() {
            const l = screen.lay;
            return { x0: Math.max(0, l.x - 8), x1: Math.min(screen.width, l.x + l.width + 8), y0: Math.max(0, l.y - 8), y1: l.y + l.height + 1 };
        }
        // Pixels of a box near a colour (each channel within tol).
        function near(img, hex, tol, box) {
            const c = Qt.color(hex);
            const r = Math.round(c.r * 255), g = Math.round(c.g * 255), b = Math.round(c.b * 255);
            const bx = box || band();
            let n = 0;
            for (let y = bx.y0; y < bx.y1; y++)
                for (let x = bx.x0; x < bx.x1; x++)
                    if (Math.abs(img.red(x, y) - r) <= tol && Math.abs(img.green(x, y) - g) <= tol && Math.abs(img.blue(x, y) - b) <= tol)
                        n++;
            return n;
        }
        // Pixels of a box lit above the night (red at least lift over it)
        // and of those, how many are warm (risen in red at least 1.4 times
        // as much as in blue): a word in gilt, however a renderer smooths
        // its small strokes.
        function ink(img, box, lift) {
            const n = Qt.color(Z.night);
            const r0 = Math.round(n.r * 255), b0 = Math.round(n.b * 255);
            let lit = 0, warm = 0;
            for (let y = box.y0; y < box.y1; y++)
                for (let x = box.x0; x < box.x1; x++) {
                    const r = img.red(x, y);
                    if (r >= r0 + lift) {
                        lit++;
                        if (r - r0 >= 1.4 * (img.blue(x, y) - b0))
                            warm++;
                    }
                }
            return { lit: lit, warm: warm };
        }
        // How many pixels of a box two pictures differ in by more than a
        // rounding of the renderer (8 of 255 in a channel).
        // Pixels of a box an ember line lights (the hairline at lineAlpha
        // over the night: ember rises in red well over green, saffron
        // only a little).
        function embers(img, box) {
            let n = 0;
            for (let y = box.y0; y < box.y1; y++)
                for (let x = box.x0; x < box.x1; x++)
                    if (img.red(x, y) > 60 && img.red(x, y) - img.green(x, y) >= 35)
                        n++;
            return n;
        }
        function differ(a, b, box) {
            const bx = box || band();
            let n = 0;
            for (let y = bx.y0; y < bx.y1; y++)
                for (let x = bx.x0; x < bx.x1; x++)
                    if (Math.abs(a.red(x, y) - b.red(x, y)) > 8 || Math.abs(a.green(x, y) - b.green(x, y)) > 8 || Math.abs(a.blue(x, y) - b.blue(x, y)) > 8)
                        n++;
            return n;
        }

        function init() {
            field.motion = 0;
            bird.motion = 0;
            field.wrong = false;
            field.keymap = "";
            field.capsLock = false;
            if (field.revealed)
                keyClick(Qt.Key_Tab);
            field.clear();
            field.takeFocus();
            verify(input().activeFocus, "the field has the keyboard");
        }

        function test_1_one_dot_for_each_character_centred() {
            const l = screen.lay;
            verify(l.dotsMax >= 12, "0179: the line holds a dozen dots at least (" + l.dotsMax + ")");
            compare(shown().length, 0, "0179: nothing typed, no dot");
            const line = named("line");
            const widths = {};
            for (let k = 1; k <= l.dotsMax + 6; k++) {
                keyClick("a");
                const row = shown();
                compare(row.length, Math.min(k, l.dotsMax), "0179: " + Math.min(k, l.dotsMax) + " dots after " + k + " keys");
                const xs = row.map(d => d.x).sort((a, b) => a - b);
                for (let i = 1; i < xs.length; i++)
                    compare(xs[i] - xs[i - 1], l.dotStep, "0179: ... evenly spaced");
                const mid = (xs[0] + xs[xs.length - 1] + l.dot) / 2;
                verify(Math.abs(mid - screen.width / 2) <= 1, "0179: ... centred (" + mid + ")");
                verify(row.every(d => d.width === l.dot && d.height === l.dot && d.radius === l.dot / 2), "0179: ... round, one size");
                verify(row.every(d => d.y === row[0].y), "0179: ... on one row");
                widths[line.width] = true;
            }
            compare(Object.keys(widths).length, 1, "0179: the line is one length for every length typed");
            for (let k = l.dotsMax + 6; k > 3; k--)
                keyClick(Qt.Key_Backspace);
            compare(shown().length, 3, "0179: a character taken away takes its dot away");
        }

        function test_2_well_clear_of_the_bird() {
            const l = screen.lay;
            type("abcdefgh");
            const air = l.dotY - l.dot / 2 - (l.y + l.height);
            verify(air >= 0.3 * l.height, "0179: more than 0.3 of the bird's height between the bird and the dots (" + air + " of " + l.height + ")");
            for (const d of shown()) {
                const p = d.mapToItem(screen, 0, 0);
                verify(p.x >= 0 && p.x + d.width <= screen.width, "0179: every dot whole across the screen");
                verify(p.y > l.y + l.height + 0.3 * l.height, "0179: ... far under the bird");
                verify(p.y + d.height < l.lineY, "0179: ... over the line");
                fuzzyCompare(p.y + d.height / 2, l.dotY, 1, "0179: ... on the row");
            }
            verify(l.lineY + 4 * l.dot < screen.height, "0179: the field and its words fit on the screen");
            // Drawn: between the bird and the dots, only the night.
            settle();
            const img = grabImage(screen);
            const gapBox = { x0: band().x0, x1: band().x1, y0: l.y + l.height + 2, y1: Math.floor(l.dotY - l.dot / 2) - 2 };
            field.visible = false;
            settle();
            const bare = grabImage(screen);
            field.visible = true;
            compare(differ(img, bare, gapBox), 0, "0179: the field draws nothing in the gap: only the bird's own night and halo");
            const dotBox = { x0: band().x0, x1: band().x1, y0: Math.floor(l.dotY - l.dot), y1: Math.ceil(l.dotY + l.dot) };
            verify(near(img, Z.saffron, 24, dotBox) >= 8 * Math.floor(l.dot * l.dot * 0.5), "0179: the dots are drawn in saffron");
        }

        function test_3_a_key_makes_nothing_new() {
            const before = all(field, []).length;
            type("abcdefghijklmnopqrstuvwxyzabcdefghijklmn");
            compare(field.count, 40);
            compare(all(field, []).length, before, "0179: 40 keys, not one item more");
            compare(all(field, []).filter(c => c.source !== undefined && String(c.source).indexOf("feather") >= 0).length, 0, "0179: no feather left");
        }

        function test_4_no_light_across_the_bird() {
            compare(typeof bird.glint, "undefined", "0179: the Simurgh has no glint");
            compare(typeof bird.shiver, "undefined", "0179: ... and no shiver");
            compare(named("glint"), null, "0179: the line sends no glint");
            bird.motion = 160;
            bird.breathing = false;
            bird.stopEntrance();
            field.motion = 160;
            wait(400);
            const quiet = grabImage(screen);
            const l = screen.lay;
            const offRow = { x0: band().x0, x1: band().x1, y0: Math.ceil(l.dotY + l.dot) + 1, y1: band().y1 };
            // (Small letters: a capital without Shift would rightly say
            // Caps Lock under the line.)
            for (const ch of "simurgh7") {
                keyClick(ch);
                for (const t of [20, 60, 120]) {
                    wait(t);
                    const img = grabImage(screen);
                    compare(differ(img, quiet, birdBox()), 0, "0179: a key sends no light across the bird (" + t + " ms)");
                    compare(differ(img, quiet, offRow), 0, "0179: ... and none along the line");
                }
            }
        }

        function test_5_a_wrong_password_is_quiet() {
            type("hunter2");
            keyClick(Qt.Key_Return);
            compare(field.text, "", "0179: the field is empty");
            bird.motion = 160;
            bird.breathing = false;
            bird.stopEntrance();
            settle();
            const before = grabImage(screen);
            field.wrong = true;
            wait(200);
            let img = grabImage(screen);
            compare(shown().length, 0, "0179: no dot");
            compare(named("ember"), null, "0179: nothing shed");
            compare(differ(img, before, birdBox()), 0, "0179: the bird stays still");
            const lineBox = { x0: band().x0, x1: band().x1, y0: screen.lay.lineY - 1, y1: screen.lay.lineY + 2 };
            verify(embers(img, lineBox) > 20, "0179: the line is ember (" + embers(img, lineBox) + ")");
            keyClick("a");
            wait(200);
            img = grabImage(screen);
            compare(embers(img, lineBox), 0, "0179: ... until the next key");
            verify(near(img, Z.night, 6, lineBox) < (lineBox.x1 - lineBox.x0) * 3 - 20, "0179: ... saffron again");
            compare(shown().length, 1);
        }

        function test_6_tab_crossfades_and_hides_at_once() {
            type("Simurgh7");
            const row = named("dots");
            field.motion = 160;
            keyClick(Qt.Key_Tab);
            wait(40);
            verify(input().opacity > 0 && input().opacity < 1, "0179: Tab: the letters come in (" + input().opacity + ")");
            verify(row.opacity > 0 && row.opacity < 1, "0179: ... while the dots go (" + row.opacity + ")");
            wait(220);
            compare(input().opacity, 1, "0179: ... in about 120 ms");
            compare(row.opacity, 0);
            const img = grabImage(screen);
            verify(near(img, Z.gilt, 20) > 20, "0179: the password in gilt");
            fuzzyCompare(input().y + input().height / 2, screen.lay.dotY, 1, "0179: ... on the dots' row");
            keyClick(Qt.Key_Tab);
            compare(input().opacity, 0, "LOGIN-TAB: hidden again at once, not faded");
            compare(input().echoMode, TextInput.Password);
            keyClick(Qt.Key_Tab);
            wait(220);
            keyClick(Qt.Key_Return);
            compare(input().opacity, 0, "LOGIN-TAB: Return hides it at once");
            keyClick(Qt.Key_Tab);
            wait(220);
            field.wrong = true;
            compare(input().opacity, 0, "LOGIN-TAB: a wrong password hides it at once");
        }

        function test_7_caps_lock_and_another_layout_said_only_then() {
            const l = screen.lay;
            const hint = named("hint");
            const below = { x0: band().x0, x1: band().x1, y0: l.lineY + 2, y1: Math.min(screen.height - 1, l.lineY + 4 * l.dot) };
            type("abc");
            compare(hint.opacity, 0, "0179: nothing to heed: nothing under the line");
            settle();
            compare(ink(grabImage(screen), below, 24).lit, 0, "0179: ... nothing drawn there");
            keyClick("D");
            verify(field.capsLock, "0179: a capital without Shift: Caps Lock is on");
            compare(hint.text, "Caps Lock");
            verify(hint.opacity > 0.5);
            compare(hint.font.pixelSize, Math.max(10, Math.round(l.dot * 1.35)), "0179: ... 1.35 dots tall");
            compare(hint.y, l.lineY + Math.round(l.dot * 1.2), "0179: ... 1.2 dots under the line");
            settle();
            const said = ink(grabImage(screen), below, 24);
            verify(said.lit > 20 && said.warm >= said.lit * 0.9, "0179: ... said in gilt under the line (" + said.lit + " lit, " + said.warm + " warm)");
            keyClick("e");
            verify(!field.capsLock, "0179: a small letter without Shift: off");
            compare(hint.opacity, 0);
            keyClick("F", Qt.ShiftModifier);
            verify(!field.capsLock, "0179: a capital with Shift: off");
            keyClick("g", Qt.ShiftModifier);
            verify(field.capsLock, "0179: a small letter with Shift: on");
            keyClick(Qt.Key_CapsLock);
            verify(!field.capsLock, "0179: the Caps Lock key turns it");
            field.keymap = "Persian";
            compare(hint.text, "Persian", "0179: another layout is named");
            field.capsLock = true;
            compare(hint.text, "Caps Lock \u00b7 Persian");
            field.keymap = "";
            field.capsLock = false;
            compare(hint.opacity, 0, "0179: ... and gone when it is not so");
        }
    }
}
EOF
    out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 "$RUNNER" -input "$work/tst_dots_$size.qml" 2>&1)
    rc=$?
    printf '%s\n' "$out"
    pass=$(grep -c '^PASS   :' <<<"$out")
    fail=$(grep -c '^FAIL!  :' <<<"$out")
    echo "login_dots $size: $pass passed, $fail failed (qmltestrunner exit $rc)"
    total_pass=$((total_pass + pass))
    total_fail=$((total_fail + fail))
    # initTestCase and cleanupTestCase are counted by Qt too: 7 tests + 2.
    ((rc == 0 && fail == 0 && pass >= 9)) || rc_all=1
done
echo "login_dots: $total_pass passed, $total_fail failed"
exit "$rc_all"
