#!/bin/bash
# simurvan:lane arch
# ADR 0280: sharp text at fractional scales. X11 apps draw at the
# screen's pixels (xwayland force_zero_scaling) and every font is set to
# grayscale smoothing with light hinting (system/etc/fonts/local.conf).
# When fontconfig is installed, the file is also read by fc-match itself;
# FONTS_SHARP_NEED_FC=1 (CI) makes a missing fc-match a failure.
set -u
ROOT=${SHELL_TEST_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
pass=0 fail=0
ok() { if eval "$2"; then pass=$((pass + 1)); else echo "FAIL $1"; fail=$((fail + 1)); fi; }
LOOK=$ROOT/system/usr/share/simurvan/hypr/look.lua
CONF=$ROOT/system/etc/fonts/local.conf
ok "X11 apps are not stretched by a fractional scale" "grep -Pzo 'xwayland = \\{[^}]*force_zero_scaling = true' '$LOOK' >/dev/null"
for want in '<edit name="antialias" mode="assign"><bool>true</bool></edit>' \
    '<edit name="hintstyle" mode="assign"><const>hintslight</const></edit>' \
    '<edit name="rgba" mode="assign"><const>none</const></edit>'; do
    ok "fonts: $want" "grep -qF '$want' '$CONF'"
done
if command -v fc-match >/dev/null 2>&1; then
    t=$(mktemp -d)
    printf '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">\n<fontconfig><dir>/usr/share/fonts</dir><cachedir>%s</cachedir><include>%s</include></fontconfig>\n' "$t" "$CONF" > "$t/fonts.conf"
    # shellcheck disable=SC2034  # read by the checks through ok's eval
    v=$(FONTCONFIG_FILE=$t/fonts.conf fc-match -v sans 2>/dev/null)
    ok "fontconfig reads it: smoothing on" "grep -q 'antialias: True' <<<\"\$v\""
    ok "fontconfig reads it: light hinting" "grep -q 'hintstyle: 1' <<<\"\$v\""
    ok "fontconfig reads it: grayscale" "grep -q 'rgba: 5' <<<\"\$v\""
    rm -rf "$t"
elif [ "${FONTS_SHARP_NEED_FC:-0}" = 1 ]; then
    echo "FAIL fc-match is missing, so fontconfig could not read the settings"
    fail=$((fail + 1))
fi
echo "fonts sharp: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
