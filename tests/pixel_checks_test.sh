#!/usr/bin/env bash
# tests/e2e/check_greeter.py and check_desktop.py against real screens
# QEMU took in earlier ISO E2E runs (tests/fixtures/shots, from the e2e/
# branches of runs 47088517012, 47102265032 and 47231049804): the login
# screen and the desktop as they drew, at 1280x800 and at 1024x768, and
# the screens a broken one leaves (black, the text login, the background
# without the shell, the boot screen). The login screen of ADR 0072
# (greeter-zafaran*.png) as Quickshell drew it in headless sway with
# software rendering, at 1280x800 and 1024x768 (2026-12-09); the Chini
# login screen before it (greeter-gpu, greeter-software, greeter-qxl-1024)
# is no longer the login screen. Each checker passes only its own screen.
# check_handoff.py's kinds of a screen on the same pictures.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E2E=$ROOT/tests/e2e
SHOTS=$ROOT/tests/fixtures/shots
PASS=0 FAIL=0
expect() { # expect CODE NAME CMD...: CMD exits with CODE
    local want=$1 name=$2 got out
    shift 2
    out=$("$@" 2>&1)
    got=$?
    if [[ $got == "$want" ]]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s: exit %s, wanted %s: %s\n' "$name" "$got" "$want" "$out"
    fi
}
greeter() { python3 "$E2E/check_greeter.py" "$@"; }
desktop() { python3 "$E2E/check_desktop.py" "$@"; }

# The login screen (ADR 0072): the Simurgh on Zafaran night with the
# login field under it, at QEMU's size and at 1024x768.
expect 0 "greeter drawn, 1280x800" greeter "$SHOTS/greeter-zafaran.png"
expect 0 "greeter drawn, 1024x768" greeter "$SHOTS/greeter-zafaran-1024.png"
for s in black text-login desktop-no-shell desktop-bare desktop-nautilus desktop-nautilus-opening desktop-qxl-1024 boot-screen boot-screen-simurgh \
    greeter-gpu greeter-software greeter-qxl-1024; do
    expect 1 "greeter refuses $s" greeter "$SHOTS/$s.png"
done
# ADR 0072, 2026-12-10: the login field is the Simurgh's hairline alone,
# no lock and no eye. The same picture with the lock and the eye painted
# over as the night (where Zafaran.js put them before) is still the login
# screen, and it is also what the boot screen asking for the passphrase
# looks like: the pixels do not tell the two apart (check_handoff.py's
# name_fields does, by E2E-GREETER-READY).
quiet=${TMPDIR:-/tmp}/pixel-checks-quiet.png
python3 - "$E2E" "$SHOTS/greeter-zafaran.png" "$quiet" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import check_handoff as c
from check_shot_edge import read_png
w, h, bpp, rows = read_png(sys.argv[2])
# Zafaran.js layout() before 2026-12-10: the icons at the longest line's ends.
s = min(h * 0.34 / 719, w * 0.5 / 747)
bw, bh = int(747 * s), int(719 * s)
y = int(h / 2 - bh / 2 - h * 0.03)
icon, gap, line_max = int(max(14, bw * 0.055)), int(bw * 0.05), bw * 1.1
line_y = int(y + bh + h * 0.06)
icon_y = int(line_y - icon / 2)
rgb = bytearray(b"".join(bytes(r[x * bpp : x * bpp + 3]) for r in rows for x in range(w)))
for x0 in (int(w / 2 - line_max / 2 - gap - icon), int(w / 2 + line_max / 2 + gap)):
    for yy in range(icon_y - 12, icon_y + icon + 12):
        for x in range(x0 - 12, x0 + icon + 12):
            rgb[(yy * w + x) * 3 : (yy * w + x) * 3 + 3] = bytes((26, 29, 36))
c.write_png(sys.argv[3], w, h, bytes(rgb))
PY
expect 0 "greeter drawn: the Simurgh and its hairline, no lock, no eye" greeter "$quiet"
field() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from check_shot_edge import read_png; from check_splash import login_field; w, h, b, r = read_png(sys.argv[2]); print(login_field(w, h, lambda x, y: r[y][x * b : x * b + 3]))' "$E2E" "$1"; }
expect 0 "the field is its hairline (no lock, no eye)" test "$(field "$quiet")" = field
expect 0 "the field with the lock and the eye is a field too" test "$(field "$SHOTS/greeter-zafaran.png")" = field
expect 0 "the boot screen alone has no field" test "$(field "$SHOTS/boot-screen-simurgh.png")" = None
expect 0 "check_splash.py: the boot screen's picture, with or without a field (the passphrase's or the login's)" python3 "$E2E/check_splash.py" "$quiet"
# Audit LOGIN-TAB: check_reveal.py, the ISO E2E's judge of the login
# screen after a password shown with Tab was refused. The field as Qt drew
# it (shell/greeter/Hairline.qml, qmltestrunner offscreen, 2026-12-10)
# over greeter-zafaran.png with its lock and eye painted out:
# greeter-reveal-hidden (abcd typed: four feathers) and
# greeter-reveal-shown (Tab: abcd in gilt).
reveal() { python3 "$E2E/check_reveal.py" "$@"; }
expect 0 "the field shown with Tab, then hidden again after a wrong password" \
    reveal "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-shown.png" "$SHOTS/greeter-reveal-hidden.png"
expect 1 "LOGIN-TAB: still shown after a wrong password is refused" \
    reveal "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-shown.png" "$SHOTS/greeter-reveal-shown.png"
expect 1 "Tab that showed nothing proves nothing" \
    reveal "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-hidden.png"
expect 1 "the empty field is not the password typed again" \
    reveal "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-shown.png" "$SHOTS/greeter-zafaran.png"
expect 2 "screens of different sizes are not compared" \
    reveal "$SHOTS/greeter-reveal-hidden.png" "$SHOTS/greeter-reveal-shown.png" "$SHOTS/greeter-zafaran-1024.png"
expect 0 "both are the login screen" greeter "$SHOTS/greeter-reveal-shown.png"
# ADR 0081: the field's feathers are a wing whose lit pattern turns at
# every key and starts somewhere new at every attempt. The login screen as
# Qt drew it (Simurgh.qml and Hairline.qml, qmltestrunner offscreen,
# software renderer, 1280x800): greeter-wing-idle (nothing typed: the wing
# at rest), greeter-wing-hidden (abcd typed), greeter-wing-shown (Tab: abcd
# in gilt), greeter-wing-after (Return, refused, abcd typed again: other
# feathers lit than before, never the characters).
expect 0 "the wing: shown with Tab, then hidden again after a wrong password, other feathers lit" \
    reveal "$SHOTS/greeter-wing-hidden.png" "$SHOTS/greeter-wing-shown.png" "$SHOTS/greeter-wing-after.png"
expect 1 "the wing: LOGIN-TAB still shown after a wrong password" \
    reveal "$SHOTS/greeter-wing-hidden.png" "$SHOTS/greeter-wing-shown.png" "$SHOTS/greeter-wing-shown.png"
expect 1 "the wing: nothing typed again is not the password typed again" \
    reveal "$SHOTS/greeter-wing-hidden.png" "$SHOTS/greeter-wing-shown.png" "$SHOTS/greeter-wing-idle.png"
expect 1 "the wing: Tab that showed nothing proves nothing" \
    reveal "$SHOTS/greeter-wing-hidden.png" "$SHOTS/greeter-wing-hidden.png" "$SHOTS/greeter-wing-after.png"
wing_kind() { [[ $(python3 "$E2E/check_handoff.py" --kind "$SHOTS/greeter-wing-$1.png" | cut -f2) == field ]]; }
for s in idle hidden shown after; do
    expect 0 "the wing ($s) is the login screen" greeter "$SHOTS/greeter-wing-$s.png"
    expect 0 "the wing ($s): the field is its hairline" test "$(field "$SHOTS/greeter-wing-$s.png")" = field
    expect 0 "the wing ($s) is the boot screen's picture with a field (check_splash.py)" python3 "$E2E/check_splash.py" "$SHOTS/greeter-wing-$s.png"
    expect 0 "the wing ($s) is a field to check_handoff.py" wing_kind "$s"
done
expect 0 "the text login is the text login" greeter --text-login "$SHOTS/text-login.png"
expect 1 "a black screen is not the text login" greeter --text-login "$SHOTS/black.png"

# The desktop: bare (97 % background), and with Nautilus open.
expect 0 "desktop drawn, bare" desktop "$SHOTS/desktop-bare.png"
expect 0 "desktop drawn, Nautilus open" desktop "$SHOTS/desktop-nautilus.png"
# At 1024x768 (qxl-vga, run 47102265032) the shell is drawn larger: the
# rail and the island are not where they are at 1280x800 and scale 1.
expect 0 "desktop drawn on qxl-vga, 1024x768, larger" desktop "$SHOTS/desktop-qxl-1024.png"
# Nautilus caught as it opened (run 47231049804): its view, (252, 252,
# 252), is within the surface's tolerance and reaches into the bottom
# fifth; the island is the lowest band there, and a workspace dot sits on
# the middle column. The same screen with the island painted over as the
# background (desktop-nautilus-no-island) is refused.
expect 0 "desktop drawn, Nautilus opening over the bottom fifth" desktop "$SHOTS/desktop-nautilus-opening.png"
for s in black text-login desktop-no-shell desktop-nautilus-no-island greeter-gpu greeter-software greeter-qxl-1024 greeter-zafaran greeter-zafaran-1024 boot-screen boot-screen-simurgh; do
    expect 1 "desktop refuses $s" desktop "$SHOTS/$s.png"
done

# The text login on the console's night (ADR 0040: colour 0 is the boot
# screen's night, Zafaran night rgb(26, 29, 36) since ADR 0070):
# text-login.png with its black made that colour. Still the text login,
# never the greeter.
expect 0 "the text login on the night console is the text login" greeter --text-login "$SHOTS/text-login-night.png"
expect 1 "greeter refuses the text login on the night console" greeter "$SHOTS/text-login-night.png"

# What check_handoff.py (ADR 0040) sorts each screen of a boot into, on
# real screens: the boot screen, the Simurgh on Zafaran night (ADR 0070;
# a 1920x1080 VM, 2026-12-08), the black frame that came before the login
# screen (run 47254330217), the login screen, and the boot screen's night.
# The boot screen before ADR 0070, the name on a blue gradient (run
# 47254330217, boot 1 at 5 s), is no longer Simurvan's boot screen.
kind() { local o; o=$(python3 "$E2E/check_handoff.py" --kind "$SHOTS/$1.png") && [[ $(cut -f2 <<<"$o") == "$2" ]]; }
expect 0 "the boot screen, the Simurgh on Zafaran night, is the splash" kind boot-screen-simurgh splash
expect 0 "the boot screen with the name (before ADR 0070) is not the splash" kind boot-screen-name dark
expect 0 "a black screen is black" kind black black
expect 0 "the login screen is a field (named greeter by when it shows)" kind greeter-zafaran field
expect 0 "the login screen at 1024x768 is a field" kind greeter-zafaran-1024 field
expect 0 "the Chini login screen (before ADR 0072) is light" kind greeter-gpu light
# ADR 0041: the console's frames are told from the rest. The text login
# on the night console is text (its glyphs are a few pixels of 16,000);
# the night alone and an empty dark screen, made here at QEMU's size.
expect 0 "the text login on the night console is text, not black" kind text-login-night text
# The desktop's bar alone on the night, the frame before the wallpaper
# (run 48953834289, Dual boot, boot 1 at 54.39 s): one solid light pill,
# 257 light samples, not glyphs. It was read as text when the screen was
# 98.22 % flat (the same frame at 97.8 % was dark).
kind_of_png() { python3 "$E2E/check_handoff.py" --kind "$1" | cut -f2; }
not_console() { local k; k=$(kind_of_png "$1") && [[ $k != text && $k != black ]]; }
expect 0 "the desktop's bar alone on the night is not text" not_console "$SHOTS/desktop-bar-night.png"
# The bar takes nothing from text beside it: the text login with the
# desktop's bar drawn over its bottom is still text.
both() { # both OUT: text-login-night with desktop-bar-night's light pill on it
    python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, _, t = read_png(sys.argv[2]); _, _, _, b = read_png(sys.argv[3])
rows = [bytes(bb if y >= 700 else tt for tt, bb in zip(t[y], b[y])) for y in range(h)]
c.write_png(sys.argv[4], w, h, b"".join(rows))' "$E2E" "$SHOTS/text-login-night.png" "$SHOTS/desktop-bar-night.png" "$1"
}
both "${TMPDIR:-/tmp}/pixel-checks-both.png"
is_text() { [[ $(kind_of_png "$1") == text ]]; }
expect 0 "the text login with the desktop's bar over its bottom is still text" is_text "${TMPDIR:-/tmp}/pixel-checks-both.png"
rm -f -- "${TMPDIR:-/tmp}/pixel-checks-both.png"
made() { # made NAME R G B: a flat 1280x800 PNG in the night's place
    python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; r, g, b = map(int, sys.argv[3:6]); c.write_png(sys.argv[2], 1280, 800, bytes((r, g, b)) * (1280 * 800))' "$E2E" "$1" "$2" "$3" "$4"
}
made_kind() { local o; o=$(python3 "$E2E/check_handoff.py" --kind "$1") && [[ $(cut -f2 <<<"$o") == "$2" ]]; }
expect 0 "the login screen without its lock and eye is a field" made_kind "$quiet" field
made "${TMPDIR:-/tmp}/pixel-checks-night.png" 26 29 36
made "${TMPDIR:-/tmp}/pixel-checks-blank.png" 17 17 17
made "${TMPDIR:-/tmp}/pixel-checks-light.png" 246 243 236
expect 0 "the night with nothing on it is night" made_kind "${TMPDIR:-/tmp}/pixel-checks-night.png" night
expect 0 "an empty dark screen is blank" made_kind "${TMPDIR:-/tmp}/pixel-checks-blank.png" blank
expect 0 "an empty light screen (the session's background) is light, never a console frame" made_kind "${TMPDIR:-/tmp}/pixel-checks-light.png" light
for s in greeter-gpu greeter-software greeter-qxl-1024 desktop-bare desktop-nautilus desktop-qxl-1024 desktop-no-shell; do
    expect 0 "$s is light, never a console frame" kind "$s" light
done
rm -f -- "${TMPDIR:-/tmp}"/pixel-checks-{night,blank,light,quiet}.png
expect 0 "the boot screen before the name is drawn is dark, not black" kind boot-screen dark

# Not a PNG the reader takes: 2, never a pass.
printf 'not a png' >"${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "greeter: not a PNG" greeter "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: not a PNG" desktop "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: no file" desktop "${TMPDIR:-/tmp}/pixel-checks-none.png"
rm -f -- "${TMPDIR:-/tmp}/pixel-checks-not.png"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
