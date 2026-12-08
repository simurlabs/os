#!/usr/bin/env bash
# tests/e2e/check_greeter.py and check_desktop.py against real screens
# QEMU took in earlier ISO E2E runs (tests/fixtures/shots, from the e2e/
# branches of runs 47088517012, 47102265032 and 47231049804): the login
# screen and the desktop as they drew, at 1280x800 and at 1024x768, and
# the screens a broken one leaves (black, the text login, the background
# without the shell, the boot screen). Each checker passes only its own
# screen. check_handoff.py's kinds of a screen on the same pictures.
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

# The login screen, drawn with the GPU (the install job's boot 1) and in
# software (the watchdog's retry).
expect 0 "greeter drawn with the GPU" greeter "$SHOTS/greeter-gpu.png"
expect 0 "greeter drawn in software" greeter "$SHOTS/greeter-software.png"
expect 0 "greeter drawn on qxl-vga, 1024x768" greeter "$SHOTS/greeter-qxl-1024.png"
for s in black text-login desktop-no-shell desktop-bare desktop-nautilus desktop-nautilus-opening desktop-qxl-1024 boot-screen boot-screen-simurgh; do
    expect 1 "greeter refuses $s" greeter "$SHOTS/$s.png"
done
# The name area is what tells the login screen from a light screen with
# the background in its corner: the bare desktop has both and no name.
no_name() { local o; o=$(greeter "$SHOTS/desktop-bare.png"); grep -q 'name area: 0 ink rows above the centre' <<<"$o"; }
expect 0 "greeter: no name area on the bare desktop" no_name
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
for s in black text-login desktop-no-shell desktop-nautilus-no-island greeter-gpu greeter-software greeter-qxl-1024 boot-screen boot-screen-simurgh; do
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
expect 0 "the login screen is light" kind greeter-gpu light
# ADR 0041: the console's frames are told from the rest. The text login
# on the night console is text (its glyphs are a few pixels of 16,000);
# the night alone and an empty dark screen, made here at QEMU's size.
expect 0 "the text login on the night console is text, not black" kind text-login-night text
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
rm -f -- "${TMPDIR:-/tmp}"/pixel-checks-{night,blank,light}.png
expect 0 "the boot screen before the name is drawn is dark, not black" kind boot-screen dark

# Not a PNG the reader takes: 2, never a pass.
printf 'not a png' >"${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "greeter: not a PNG" greeter "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: not a PNG" desktop "${TMPDIR:-/tmp}/pixel-checks-not.png"
expect 2 "desktop: no file" desktop "${TMPDIR:-/tmp}/pixel-checks-none.png"
rm -f -- "${TMPDIR:-/tmp}/pixel-checks-not.png"

echo "$PASS passed, $FAIL failed"
((FAIL == 0))
