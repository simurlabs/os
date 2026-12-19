#!/usr/bin/env bash
# tests/e2e/check_greeter.py and check_desktop.py against real screens
# QEMU took in earlier ISO E2E runs (tests/fixtures/shots, from the e2e/
# branches of runs 47088517012, 47102265032 and 47231049804): the login
# screen and the desktop as they drew, at 1280x800 and at 1024x768, and
# the screens a broken one leaves (black, the text login, the background
# without the shell, the boot screen). The login screen of ADR 0179
# (greeter-dots-*.png) as Qt draws it with software rendering, at 1280x800
# and 1024x768 (2026-12-16); the wing's login screen before it
# (greeter-zafaran*.png, ADR 0072/0081) and the Porcelain one before that
# (greeter-gpu, greeter-software, greeter-qxl-1024) are no longer the
# login screen. Each checker passes only its own screen.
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

# The login screen (ADR 0072, its field a row of dots since ADR 0179): the
# Simurgh on Zafaran night with the login field under it, as Qt draws it
# (Simurgh.qml and Hairline.qml, qmltestrunner offscreen, software
# renderer, 2026-12-16; the same renderer as headless sway's), at QEMU's
# 1280x800 and at 1024x768: greeter-dots-idle (nothing typed),
# greeter-dots-hidden (abcd typed: four dots), greeter-dots-shown (Tab:
# abcd in gilt), greeter-dots-after (Return, refused, abcd typed again).
expect 0 "greeter drawn, 1280x800" greeter "$SHOTS/greeter-dots-idle.png"
expect 0 "greeter drawn, 1024x768" greeter "$SHOTS/greeter-dots-1024.png"
for s in black text-login desktop-no-shell desktop-bare desktop-nautilus desktop-nautilus-opening desktop-qxl-1024 boot-screen boot-screen-simurgh \
    greeter-gpu greeter-software greeter-qxl-1024; do
    expect 1 "greeter refuses $s" greeter "$SHOTS/$s.png"
done
# The wing's login screen (ADR 0072/0081, real screens of an ISO E2E run):
# its hairline sat close under the bird. Still read as the login screen,
# so the login bench can time a build from before ADR 0179 against one
# after it.
for s in greeter-zafaran greeter-zafaran-1024; do
    expect 0 "0179: the wing's login screen is still read as one, for the bench ($s)" greeter "$SHOTS/$s.png"
done
field() { python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from check_shot_edge import read_png; from check_splash import login_field; w, h, b, r = read_png(sys.argv[2]); print(login_field(w, h, lambda x, y: r[y][x * b : x * b + 3]))' "$E2E" "$1"; }
expect 0 "the boot screen alone has no field" test "$(field "$SHOTS/boot-screen-simurgh.png")" = None
# Audit LOGIN-TAB: check_reveal.py, the ISO E2E's judge of the login
# screen after a password shown with Tab was refused.
reveal() { python3 "$E2E/check_reveal.py" "$@"; }
expect 0 "the dots: shown with Tab, then hidden again after a wrong password" \
    reveal "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-shown.png" "$SHOTS/greeter-dots-after.png"
expect 1 "the dots: LOGIN-TAB still shown after a wrong password" \
    reveal "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-shown.png" "$SHOTS/greeter-dots-shown.png"
expect 1 "the dots: nothing typed again is not the password typed again" \
    reveal "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-shown.png" "$SHOTS/greeter-dots-idle.png"
expect 1 "the dots: Tab that showed nothing proves nothing" \
    reveal "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-after.png"
expect 2 "screens of different sizes are not compared" \
    reveal "$SHOTS/greeter-dots-hidden.png" "$SHOTS/greeter-dots-shown.png" "$SHOTS/greeter-dots-1024.png"
dots_kind() { [[ $(python3 "$E2E/check_handoff.py" --kind "$SHOTS/greeter-dots-$1.png" | cut -f2) == field ]]; }
for s in idle hidden shown after; do
    expect 0 "the dots ($s) are the login screen" greeter "$SHOTS/greeter-dots-$s.png"
    expect 0 "the dots ($s): the field is its hairline" test "$(field "$SHOTS/greeter-dots-$s.png")" = field
    expect 0 "the dots ($s) are the boot screen's picture with a field (check_splash.py)" python3 "$E2E/check_splash.py" "$SHOTS/greeter-dots-$s.png"
    expect 0 "the dots ($s) are a field to check_handoff.py" dots_kind "$s"
done
# At scale 2 (QEMU's qxl, 1024x768: GPU E2E run 49664596940) the dot's
# floor of 6 logical pixels puts the hairline 8 device pixels lower than at
# scale 1; it is still the field.
expect 0 "the dots at scale 2 (qxl) are the login screen" greeter "$SHOTS/greeter-dots-scale2.png"
expect 0 "the dots at scale 2: the field is its hairline" test "$(field "$SHOTS/greeter-dots-scale2.png")" = field
expect 0 "the text login is the text login" greeter --text-login "$SHOTS/text-login.png"
expect 1 "a black screen is not the text login" greeter --text-login "$SHOTS/black.png"

# The desktop: bare (97 % background), and with Nautilus open.
expect 0 "desktop drawn, bare" desktop "$SHOTS/desktop-bare.png"
expect 0 "desktop drawn, Nautilus open" desktop "$SHOTS/desktop-nautilus.png"
# At 1024x768 (qxl-vga, run 47102265032) the shell is drawn larger: the
# rail and the island are not where they are at 1280x800 and scale 1.
expect 0 "desktop drawn on qxl-vga, 1024x768, larger" desktop "$SHOTS/desktop-qxl-1024.png"
# ADR 0186, 0187: the Night bar (a real Quickshell frame of the shell, drawn
# by sway's headless backend at 1280x800 and 1024x768), and the same
# night with no bar on it.
expect 0 "desktop drawn, the Night bar" desktop "$SHOTS/desktop-shab-bar.png"
expect 0 "desktop drawn, the Night bar at 1024x768" desktop "$SHOTS/desktop-shab-bar-1024.png"
# ADR 0239: the bar 34 px tall with the Simurgh as its launcher, drawn in
# the accent (the Night frame above, its bar redrawn with SimurghMark.qml
# as Qt Quick's software renderer draws it, qml6 offscreen, 2026-12-19):
# drawn. The same with no accent left in it (the theme's colour not
# reaching the bar) is refused.
expect 0 "desktop drawn, the 34 px bar with the Simurgh launcher" desktop "$SHOTS/desktop-simurgh-bar.png"
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, bpp, t = read_png(sys.argv[2])
near = lambda p: max(abs(p[k] - (0xD9, 0xB6, 0x6C)[k]) for k in range(3)) <= 40
px = lambda x, y: tuple(t[y][x * bpp:x * bpp + 3])
c.write_png(sys.argv[3], w, h, b"".join(bytes(v for x in range(w) for v in ((26, 29, 36) if y >= h - 34 and near(px(x, y)) else px(x, y))) for y in range(h)))' "$E2E" "$SHOTS/desktop-simurgh-bar.png" "${TMPDIR:-/tmp}/pixel-checks-simurgh-noaccent.png"
expect 1 "desktop refuses a bar with no accent in it" desktop "${TMPDIR:-/tmp}/pixel-checks-simurgh-noaccent.png"
# qxl-vga draws the shell at scale 2 (GPU E2E on 506fa94: 1024x768, the
# bar's surface 78 rows, twice its 39): the 1024x768 frame with every row
# of its bottom 60 drawn twice, as the bar at scale 2.
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, bpp, t = read_png(sys.argv[2])
rgb = lambda r: bytes(b for x in range(w) for b in r[x * bpp:x * bpp + 3])
low = [t[y] for y in range(h - 60, h) for _ in (0, 1)]
rows = [rgb(r) for r in t[60:h - 60] + low]
c.write_png(sys.argv[3], w, h, b"".join(rows))' "$E2E" "$SHOTS/desktop-shab-bar-1024.png" "${TMPDIR:-/tmp}/pixel-checks-night-scale2.png"
expect 0 "desktop drawn, the Night bar at scale 2 (qxl-vga)" desktop "${TMPDIR:-/tmp}/pixel-checks-night-scale2.png"
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, bpp, t = read_png(sys.argv[2])
rgb = lambda r: bytes(b for x in range(w) for b in r[x * bpp:x * bpp + 3])
rows = [rgb(t[y] if y < h - 60 else t[0]) for y in range(h)]
c.write_png(sys.argv[3], w, h, b"".join(rows))' "$E2E" "$SHOTS/desktop-shab-bar.png" "${TMPDIR:-/tmp}/pixel-checks-night-nobar.png"
expect 1 "desktop refuses the Night night with no bar" desktop "${TMPDIR:-/tmp}/pixel-checks-night-nobar.png"
# ADR 0231: Sunset, the default, is the same bar in its own colours over
# its picture: the Night frame recoloured, its night a sunset gradient (no
# two neighbours alike, as a photograph), and then with no bar on it.
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, bpp, t = read_png(sys.argv[2])
swap = {(0x1A, 0x1D, 0x24): (0x21, 0x17, 0x1C), (0x32, 0x37, 0x45): (0x3F, 0x2D, 0x35), (0xD9, 0xB6, 0x6C): (0xF5, 0xBC, 0x7A)}
near = lambda p, q: max(abs(p[k] - q[k]) for k in range(3)) <= 12
def px(x, y, bar):
    p = tuple(t[y][x * bpp:x * bpp + 3])
    if bar or y < h - 60:
        if near(p, (0x14, 0x17, 0x1D)) and (y < h - 60 or not bar):
            return (60 + (x * 7 + y) % 120, 30 + (y * 3 + x) % 70, 50 + (x + y * 5) % 90)
        for a, b in swap.items():
            if near(p, a):
                return b
        return p
    return (60 + (x * 7 + y) % 120, 30 + (y * 3 + x) % 70, 50 + (x + y * 5) % 90)
bar = sys.argv[4] == "bar"
c.write_png(sys.argv[3], w, h, b"".join(bytes(v for x in range(w) for v in px(x, y, bar)) for y in range(h)))' "$E2E" "$SHOTS/desktop-shab-bar.png" "${TMPDIR:-/tmp}/pixel-checks-sunset.png" bar
expect 0 "desktop drawn, the Sunset bar over its picture" desktop "${TMPDIR:-/tmp}/pixel-checks-sunset.png"
python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c; from check_shot_edge import read_png
w, h, bpp, t = read_png(sys.argv[2])
c.write_png(sys.argv[3], w, h, b"".join(bytes(v for x in range(w) for v in (60 + (x * 7 + y) % 120, 30 + (y * 3 + x) % 70, 50 + (x + y * 5) % 90)) for y in range(h)))' "$E2E" "$SHOTS/desktop-shab-bar.png" "${TMPDIR:-/tmp}/pixel-checks-sunset-nobar.png"
expect 1 "desktop refuses the Sunset picture with no bar" desktop "${TMPDIR:-/tmp}/pixel-checks-sunset-nobar.png"
# Nautilus caught as it opened (run 47231049804): its view, (252, 252,
# 252), is within the surface's tolerance and reaches into the bottom
# fifth; the island is the lowest band there, and a workspace dot sits on
# the middle column. The same screen with the island painted over as the
# background (desktop-nautilus-no-island) is refused.
expect 0 "desktop drawn, Nautilus opening over the bottom fifth" desktop "$SHOTS/desktop-nautilus-opening.png"
for s in black text-login desktop-no-shell desktop-nautilus-no-island greeter-gpu greeter-software greeter-qxl-1024 greeter-zafaran greeter-zafaran-1024 greeter-dots-idle boot-screen boot-screen-simurgh; do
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
expect 0 "the login screen is a field (named greeter by when it shows)" kind greeter-dots-idle field
expect 0 "the login screen at 1024x768 is a field" kind greeter-dots-1024 field
expect 0 "the wing's login screen (before ADR 0179) is a field too" kind greeter-zafaran field
expect 0 "the Porcelain login screen (before ADR 0072) is light" kind greeter-gpu light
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
# ADR 0183: the night as the emulated card shows it for the moment its
# driver sets the mode (bochs-drm writes VBE's enable 0 first): QEMU draws
# the video memory, the console's night (bytes 24 1d 1a 00), through its
# legacy VGA path, 256 colours, each pixel doubled, OVMF's RGB332
# palette: green stripes. Main's real frame (ISO E2E run 49676334585,
# 0f03f344, boot 1 at 3.239 s; the same frame on PR #266 at 3.944 s) is
# the mode set; the same stripes from any colour but the night are not.
expect 0 "the night through the legacy VGA path (a mode set, run 49676334585) is modeset" kind night-vbe-off modeset
stripes() { # stripes PNG B G R: a 1280x800 screen of those bytes through QEMU's legacy 256-colour path
    python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import check_handoff as c
pal = lambda v: ((v >> 5) * 32, ((v >> 2) & 7) * 32, (v & 3) * 64)
b = [int(v) for v in sys.argv[3:6]] + [0]
row = b"".join(bytes(pal(b[(x // 2) % 4])) for x in range(1280))
c.write_png(sys.argv[2], 1280, 800, row * 800)' "$E2E" "$@"
}
stripes "${TMPDIR:-/tmp}/pixel-checks-vbe-night.png" 36 29 26
stripes "${TMPDIR:-/tmp}/pixel-checks-vbe-blank.png" 17 17 17
expect 0 "the night's bytes through the legacy path, made here, are modeset" made_kind "${TMPDIR:-/tmp}/pixel-checks-vbe-night.png" modeset
expect 1 "another colour's bytes through the legacy path are not" made_kind "${TMPDIR:-/tmp}/pixel-checks-vbe-blank.png" modeset
rm -f -- "${TMPDIR:-/tmp}"/pixel-checks-vbe-{night,blank}.png

# Not a PNG the reader takes: 2, never a pass.
printf 'not a png' >"${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "greeter: not a PNG" greeter "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: not a PNG" desktop "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: no file" desktop "${TMPDIR:-/tmp}/pixel-checks-none.png"
rm -f -- "${TMPDIR:-/tmp}/pixel-checks-not.png"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
