#!/usr/bin/env bash
# simurvan:lane arch
# simurvan:exclusive
# The boot screen's Caps Lock hint (ADR 0091) drawn by Plymouth itself: the
# real simurvan.script and its images in plymouthd, on its X11 renderer in
# an X server of each size (Xvfb), as tests/boot_dots_test.sh runs them, the
# passphrase asked as systemd asks it, Caps Lock turned with its key
# (xdotool), the screen read back (tests/boot_caps.py says what each
# picture must be).
#
#   - before an ask, or with Caps Lock off: nothing under the line, and
#     Caps Lock asked only while a passphrase is asked;
#   - Caps Lock on: the login screen's words, pixel for pixel in its place,
#     centred, whole, clear of the line and the dots; the dots and the line
#     unchanged; nothing moves; with typing, a wrong passphrase, and gone
#     once it is off or the passphrase given in;
#   - at 800x600, 1024x768, 1366x768, 1920x1080, 2560x1440, 2560x1600,
#     3840x2160, an ultrawide 3440x1440 and a portrait 1200x1920.
#
# Plymouth's X11 renderer does not answer Plymouth.GetCapslockState() (the
# DRM and frame-buffer renderers do): tests/plymouth/caps_x11.c, built here
# and preloaded into plymouthd alone, answers it from the X server's Caps
# Lock.
#
#   sudo tests/boot_caps_test.sh            (every size)
#   sudo BOOT_CAPS_SIZES="1920x1080" tests/boot_caps_test.sh
#
# Needs what tests/boot_dots_test.sh needs, a C compiler with Xlib's
# headers (Arch: base-devel, libx11; apt: gcc, libx11-dev) and Inter
# 4.1's Inter.ttc (Arch: inter-font; elsewhere BOOT_CAPS_INTER=FILE). CI:
# the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SIZES=${BOOT_CAPS_SIZES:-800x600 1024x768 1366x768 1920x1080 2560x1440 2560x1600 3840x2160 3440x1440 1200x1920}
INTER=${BOOT_CAPS_INTER:-/usr/share/fonts/inter/Inter.ttc}

missing=()
for c in plymouthd plymouth Xvfb xdotool script python3 cc; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
command -v import >/dev/null 2>&1 || command -v magick >/dev/null 2>&1 || missing+=("ImageMagick's import")
python3 -c 'import PIL' 2>/dev/null || missing+=("python3 Pillow")
x11=$(find /usr/lib /usr/lib64 -path '*plymouth/renderers/x11.so' -print -quit 2>/dev/null)
[[ -n $x11 ]] || missing+=("Plymouth's X11 renderer")
[[ -r $INTER ]] || missing+=("Inter.ttc ($INTER)")
if ((${#missing[@]})); then
    echo "boot_caps_test: missing: ${missing[*]}" >&2
    exit 1
fi
if ((EUID != 0)); then
    echo "boot_caps_test: plymouthd needs root" >&2
    exit 1
fi

out=${BOOT_CAPS_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/boot-caps.XXXXXX")}
mkdir -p "$out"
if ! cc -Wall -Wextra -Werror -shared -fPIC -o "$out/caps_x11.so" "$ROOT/tests/plymouth/caps_x11.c" -lX11; then
    echo "boot_caps_test: tests/plymouth/caps_x11.c did not build" >&2
    exit 1
fi
# shellcheck disable=SC2086 # one word per size
BOOT_CAPS_INTER=$INTER PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tests/boot_caps.py" "$out" "$out/caps_x11.so" $SIZES
rc=$?
echo "pictures: $out"
exit "$rc"
