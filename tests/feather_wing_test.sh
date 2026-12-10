#!/usr/bin/env bash
# The login screen's feather wing (ADR 0081, shell/greeter/Hairline.qml)
# drawn by Qt itself: qmltestrunner on the offscreen platform with Qt
# Quick's software renderer (no compositor, no GPU) loads the field over
# the night with the Simurgh, types into it and takes its pictures
# (TestCase.grabImage), at 1024x768, 1920x1080 and 2560x1600.
#
#   - the length is not on the screen: with the same pattern, a password of
#     1, 2, 5, 8, 13, 24, 32, 33, 64 or 100 characters is the same picture,
#     pixel for pixel; typed key by key, always Z.wing feathers, Z.wingLit
#     of them lit, the line one length;
#   - a key makes no image: the field holds as many images after 40 keys
#     as before the first;
#   - the wing fans along a curve that rises to its tips, the middle
#     feather upright, every feather whole on the screen, under the bird
#     and over the line;
#   - each key sends a glint from the centre along the line (none with
#     motion reduced);
#   - a wrong password sheds the lit feathers in ember, which drift and
#     fade (with motion reduced: stay, still, until the next key), and the
#     field is empty;
#   - Tab: the feathers give way to the password in gilt over about 120 ms,
#     and it is hidden again at once;
#   - Caps Lock or another layout: a tiny gilt word under the line, only
#     then.
#
#   tests/feather_wing_test.sh
#
# Needs Qt 6's qmltestrunner with the QtTest and QtQuick QML modules (Arch:
# qt6-declarative, qt6-svg; Debian: qt6-declarative-dev-tools,
# qml6-module-qttest, qml6-module-qtquick, libqt6svg6). CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
RUNNER=${SIMURVAN_QMLTESTRUNNER:-}
if [[ -z $RUNNER ]]; then
    for c in /usr/lib/qt6/bin/qmltestrunner /usr/lib/*/qt6/bin/qmltestrunner qmltestrunner6 qmltestrunner; do
        if command -v "$c" >/dev/null 2>&1; then RUNNER=$c; break; fi
    done
fi
[[ -n $RUNNER ]] || { echo "feather_wing_test: missing: qmltestrunner (Qt 6)" >&2; exit 1; }

work=$(mktemp -d "${TMPDIR:-/tmp}/feather-wing.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

total_pass=0
total_fail=0
rc_all=0
for size in 1024x768 1920x1080 2560x1600; do
    W=${size%x*} H=${size#*x}
    cat >"$work/tst_wing_$size.qml" <<EOF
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
        name: "FeatherWing_$size"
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
        function images(suffix) {
            return all(field, []).filter(c => c.source !== undefined && String(c.source).endsWith(suffix));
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
        // The field's band: from well above the feathers to under the words.
        function band() {
            const l = screen.lay;
            return { x0: Math.floor(screen.width / 2 - l.lineMax / 2) - 4, x1: Math.ceil(screen.width / 2 + l.lineMax / 2) + 4,
                     y0: l.featherY - 2 * l.featherH, y1: Math.min(screen.height - 1, l.lineY + 3 * l.gap) };
        }
        // Pixels of the band near a colour (each channel within tol).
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
        function settle() {
            wait(30);
        }
        // Pixels of a box lit above the night (red at least lift over it)
        // and of those, how many are warm (risen in red at least 1.4 times
        // as much as in blue: gilt over the night rises 1.8 times, a grey
        // or white word 1): a word in gilt, however a renderer smooths its
        // small strokes.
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
        // How many pixels of the band two pictures differ in by more than
        // a rounding of the renderer (8 of 255 in a channel).
        function differ(a, b) {
            const bx = band();
            let n = 0;
            for (let y = bx.y0; y < bx.y1; y++)
                for (let x = bx.x0; x < bx.x1; x++)
                    if (Math.abs(a.red(x, y) - b.red(x, y)) > 8 || Math.abs(a.green(x, y) - b.green(x, y)) > 8 || Math.abs(a.blue(x, y) - b.blue(x, y)) > 8)
                        n++;
            return n;
        }

        function init() {
            field.motion = 0;
            field.wrong = false;
            // (Guarded: a field without them fails the tests, not init.)
            if (field.keymap !== undefined) {
                field.keymap = "";
                field.capsLock = false;
            }
            if (field.revealed)
                keyClick(Qt.Key_Tab);
            field.clear();
            field.takeFocus();
            verify(input().activeFocus, "the field has the keyboard");
        }

        function test_1_the_length_is_not_on_the_screen() {
            // The same pattern (seed, one key) for each length: the field's
            // picture must not change (the software renderer may round an
            // edge pixel differently by a level or two between frames; a
            // feather or a line step more is tens of pixels far apart). A
            // field that draws a feather a character, or a line a step a
            // character, fails here.
            let first = null;
            const lengths = [1, 2, 5, 8, 13, 24, 32, 33, 64, 100];
            for (const n of lengths) {
                field.clear();
                if (field.seed !== undefined) {
                    field.seed = 3;
                    field.step = 0;
                }
                input().text = "x".repeat(n);
                compare(field.count, n);
                settle();
                const img = grabImage(screen);
                if (first === null)
                    first = img;
                else
                    compare(differ(img, first), 0, "0081: a password of " + n + " characters is drawn as one of " + lengths[0] + " ($size)");
            }
        }

        function test_2_key_by_key_always_the_same_wing() {
            const wing = images("art/feather.png");
            compare(wing.length, Z.wing, "0081: always " + Z.wing + " feathers");
            const line = named("line");
            let widths = {};
            for (let k = 1; k <= 40; k++) {
                keyClick("a");
                compare(images("art/feather.png").length, Z.wing, "0081: still " + Z.wing + " feathers after " + k + " keys");
                compare(wing.filter(f => f.opacity === 1).length, Z.wingLit, "0081: " + Z.wingLit + " lit after " + k + " keys");
                compare(wing.filter(f => Math.abs(f.opacity - Z.wingRest) < 1e-6).length, Z.wing - Z.wingLit, "0081: the rest at rest after " + k + " keys");
                widths[line.width] = true;
            }
            compare(Object.keys(widths).length, 1, "0081: the line is one length for every length typed");
            compare(line.width, screen.lay.lineOpen);
        }

        function test_3_a_key_turns_the_pattern() {
            const wing = images("art/feather.png");
            keyClick("a");
            let was = wing.map(f => f.opacity === 1);
            for (let k = 0; k < 12; k++) {
                keyClick("b");
                const now = wing.map(f => f.opacity === 1);
                const turned = now.filter((v, i) => v !== was[i]).length;
                verify(turned > 0 && turned < Z.wing, "0081: a key relights some feathers, never none or all (" + turned + ")");
                was = now;
            }
            keyClick(Qt.Key_Backspace);
            const back = wing.map(f => f.opacity === 1);
            verify(back.some((v, i) => v !== was[i]), "0081: so does a character taken away");
        }

        function test_4_a_key_makes_no_image() {
            const before = all(field, []).filter(c => c.source !== undefined).length;
            type("abcdefghijklmnopqrstuvwxyzabcdefghijklmn");
            compare(field.count, 40);
            const after = all(field, []).filter(c => c.source !== undefined).length;
            compare(after, before, "0081: 40 keys, not one image more");
        }

        function test_5_the_wing_rises_to_its_tips_whole_on_the_screen() {
            const wing = images("art/feather.png");
            const l = screen.lay;
            const foot = f => f.mapToItem(screen, f.width / 2, f.height);
            const mid = wing[(Z.wing - 1) / 2];
            verify(foot(wing[0]).y < foot(mid).y - 1 && foot(wing[Z.wing - 1]).y < foot(mid).y - 1, "0081: the tips stand higher than the middle");
            verify(Math.abs(foot(wing[0]).y - foot(wing[Z.wing - 1]).y) < 1, "0081: ... both tips alike");
            fuzzyCompare(mid.rotation + Z.featherLean, 0, 1e-6, "0081: the middle feather stands upright");
            verify(wing.slice(0, (Z.wing - 1) / 2).every(f => f.mirror) && wing.slice((Z.wing + 1) / 2).every(f => !f.mirror), "0081: the left half leans left, the right half right");
            for (let i = 1; i < Z.wing; i++)
                verify(foot(wing[i]).x > foot(wing[i - 1]).x, "0081: left to right");
            for (const f of wing) {
                const pts = [[0, 0], [f.width, 0], [0, f.height], [f.width, f.height]].map(p => f.mapToItem(screen, p[0], p[1]));
                const xs = pts.map(p => p.x), ys = pts.map(p => p.y);
                verify(Math.min(...xs) >= 0 && Math.max(...xs) <= screen.width, "0081: every feather whole across the screen");
                verify(Math.min(...ys) > l.y + l.height, "0081: ... under the bird ($size)");
                verify(Math.max(...ys) < l.lineY, "0081: ... over the line ($size)");
                verify(Math.min(...xs) >= screen.width / 2 - l.lineOpen / 2 - 1 && Math.max(...xs) <= screen.width / 2 + l.lineOpen / 2 + 1, "0081: ... no wider than the open line");
            }
            // Drawn: nothing typed, no feather lit (between the bird and
            // the line nothing is saffron), only the quiet wing at rest.
            compare(field.count, 0);
            const img = grabImage(screen);
            const air = { x0: band().x0, x1: band().x1, y0: l.y + l.height + 1, y1: l.lineY - 1 };
            compare(near(img, Z.saffron, 24, air), 0, "0081: nothing typed, nothing lit");
            const quiet = near(img, Z.night, 6, air);
            verify((air.x1 - air.x0) * (air.y1 - air.y0) - quiet > 20, "0081: ... and the wing at rest is there");
        }

        function test_6_a_key_sends_a_glint_from_the_centre() {
            const glint = named("glint");
            keyClick("a");
            verify(!glint.visible, "0081: motion reduced: no glint");
            field.motion = 160;
            keyClick("b");
            wait(60);
            verify(glint.visible, "0081: a key sends a glint");
            verify(glint.run > 0 && glint.run < 1);
            fuzzyCompare(glint.x + glint.width / 2, screen.width / 2, 1, "0081: ... centred on the line");
            fuzzyCompare(glint.y + glint.height / 2, screen.lay.lineY + 0.5, 1, "0081: ... on the line");
            const early = glint.width;
            wait(120);
            verify(glint.width > early, "0081: ... and runs out from the centre");
            tryVerify(() => !glint.visible, 2000, "0081: ... and is gone");
            // Drawn: at a third of its run its two points light the line
            // off the centre.
            field.motion = 0;
            glint.run = 0.33;
            settle();
            const lit = grabImage(screen);
            glint.run = 1;
            settle();
            const dark = grabImage(screen);
            const y = screen.lay.lineY;
            let brighter = 0;
            for (let x = Math.floor(screen.width / 2 - screen.lay.lineOpen / 2); x < screen.width / 2 + screen.lay.lineOpen / 2; x++)
                for (let dy = -2; dy <= 2; dy++)
                    if (lit.red(x, y + dy) > dark.red(x, y + dy) + 20)
                        brighter++;
            verify(brighter >= 6, "0081: the glint is drawn on the line (" + brighter + " pixels)");
        }

        function test_7_a_wrong_password_sheds_in_ember() {
            type("hunter2");
            const shedding = images("art/feather.png").map(f => f.opacity === 1);
            keyClick(Qt.Key_Return);
            compare(field.text, "", "0081: the field is empty");
            field.wrong = true;
            settle();
            const ember = images("art/feather-ember.png");
            compare(ember.filter(e => e.visible).length, Z.wingLit, "0081: the lit feathers are shed");
            verify(ember.every((e, i) => e.visible === shedding[i]), "0081: ... those that were lit");
            let img = grabImage(screen);
            const e1 = near(img, Z.ember, 20);
            verify(e1 > 20, "0081: motion reduced: the shed feathers stay, ember (" + e1 + " pixels)");
            keyClick("a");
            settle();
            img = grabImage(screen);
            compare(near(img, Z.ember, 20), 0, "0081: ... until the next key");
            // With motion: they loosen, drift out and down, and fade.
            field.motion = 160;
            field.clear();
            type("hunter2");
            keyClick(Qt.Key_Return);
            // Where they stood: the wing's own feathers.
            const rest = images("art/feather.png");
            field.wrong = true;
            wait(400);
            const loose = named("ember").loosen;
            verify(loose > 0 && loose < 1, "0081: the feathers loosen (" + loose + ")");
            const vis = ember.filter(e => e.visible);
            compare(vis.length, Z.wingLit);
            verify(vis.every(e => e.y > rest[ember.indexOf(e)].y), "0081: ... drift down");
            verify(vis.every(e => { const r = rest[ember.indexOf(e)]; return r.x === e.x || (e.x - r.x) * (r.x + r.width / 2 - screen.width / 2) > 0; }), "0081: ... and out");
            verify(vis.every(e => e.opacity < 1), "0081: ... fade");
            verify(vis.every(e => Math.abs(e.y - rest[ember.indexOf(e)].y) <= named("ember").drift + 1 && Math.abs(e.x - rest[ember.indexOf(e)].x) <= named("ember").drift + 1), "0081: ... only a few pixels");
            tryVerify(() => !named("ember").visible, 3000, "0081: ... and are gone");
            img = grabImage(screen);
            compare(near(img, Z.ember, 20, { x0: band().x0, x1: band().x1, y0: band().y0, y1: screen.lay.lineY - 1 }), 0, "0081: no ember feather left");
        }

        function test_8_tab_crossfades_and_hides_at_once() {
            type("Simurgh7");
            const plumage = named("plumage");
            field.motion = 160;
            keyClick(Qt.Key_Tab);
            wait(40);
            verify(input().opacity > 0 && input().opacity < 1, "0081: Tab: the letters come in (" + input().opacity + ")");
            verify(plumage.opacity > 0 && plumage.opacity < 1, "0081: ... while the feathers go (" + plumage.opacity + ")");
            wait(220);
            compare(input().opacity, 1, "0081: ... in about 120 ms");
            compare(plumage.opacity, 0);
            let img = grabImage(screen);
            verify(near(img, Z.gilt, 20) > 20, "0081: the password in gilt");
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

        function test_9_caps_lock_and_another_layout_said_only_then() {
            const hint = named("hint");
            const below = { x0: band().x0, x1: band().x1, y0: screen.lay.lineY + 2, y1: Math.min(screen.height - 1, screen.lay.lineY + 3 * screen.lay.gap) };
            type("abc");
            compare(hint.opacity, 0, "0081: nothing to heed: nothing under the line");
            settle();
            compare(ink(grabImage(screen), below, 24).lit, 0, "0081: ... nothing drawn there");
            keyClick("D");
            verify(field.capsLock, "0081: a capital without Shift: Caps Lock is on");
            compare(hint.text, "Caps Lock");
            verify(hint.opacity > 0.5);
            settle();
            const said = ink(grabImage(screen), below, 24);
            verify(said.lit > 20 && said.warm >= said.lit * 0.9, "0081: ... said in gilt under the line (" + said.lit + " lit, " + said.warm + " warm)");
            verify(hint.font.pixelSize < screen.lay.featherH, "0081: ... tiny");
            keyClick("e");
            verify(!field.capsLock, "0081: a small letter without Shift: off");
            compare(hint.opacity, 0);
            keyClick("F", Qt.ShiftModifier);
            verify(!field.capsLock, "0081: a capital with Shift: off");
            keyClick("g", Qt.ShiftModifier);
            verify(field.capsLock, "0081: a small letter with Shift: on");
            keyClick("1");
            verify(field.capsLock, "0081: no letter says nothing");
            keyClick(Qt.Key_CapsLock);
            verify(!field.capsLock, "0081: the Caps Lock key turns it");
            field.keymap = "Persian";
            compare(hint.text, "Persian", "0081: another layout is named");
            verify(hint.opacity > 0.5);
            field.capsLock = true;
            compare(hint.text, "Caps Lock \u00b7 Persian");
            field.keymap = "";
            field.capsLock = false;
            compare(hint.opacity, 0, "0081: ... and gone when it is not so");
        }
    }
}
EOF
    out=$(QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 "$RUNNER" -input "$work/tst_wing_$size.qml" 2>&1)
    rc=$?
    printf '%s\n' "$out"
    pass=$(grep -c '^PASS   :' <<<"$out")
    fail=$(grep -c '^FAIL!  :' <<<"$out")
    echo "feather_wing $size: $pass passed, $fail failed (qmltestrunner exit $rc)"
    total_pass=$((total_pass + pass))
    total_fail=$((total_fail + fail))
    # initTestCase and cleanupTestCase are counted by Qt too: 9 tests + 2.
    ((rc == 0 && fail == 0 && pass >= 11)) || rc_all=1
done
echo "feather_wing: $total_pass passed, $total_fail failed"
exit "$rc_all"
