#!/usr/bin/env bash
# The boot screen's passphrase field (ADR 0083) drawn by Plymouth itself:
# the real simurvan.script and its images in plymouthd, on its X11 renderer
# in an X server of each size (Xvfb), the passphrase asked as systemd asks
# it, keys typed into it, the screen read back (tests/boot_wing.py says
# what each picture must be).
#
#   - the wing stands where the login screen's stands, to the pixel, whole,
#     centred, between the bird and the line, at every size: 800x600,
#     1024x768, 1366x768, 1920x1080, 2560x1440, 2560x1600, 3840x2160, an
#     ultrawide 3440x1440 and a portrait 1200x1920;
#   - a passphrase of 1 to 100 characters: always 7 of 13 feathers lit in
#     the wing's pattern, the line one length, the same picture as every
#     length 13 keys from it; nothing moves between keys;
#   - a wrong passphrase: the feathers it lit in ember, the line ember at
#     rest, until the next key; another disk asked after an answer: no ember.
#
#   sudo tests/boot_wing_test.sh            (every size)
#   sudo BOOT_WING_SIZES="1920x1080" tests/boot_wing_test.sh
#
# Needs root (plymouthd), Plymouth with its X11 renderer (Arch: plymouth,
# gtk3; Debian: plymouth, plymouth-x11), Xvfb, xdotool, ImageMagick's
# import, util-linux's script and Python's Pillow. CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SIZES=${BOOT_WING_SIZES:-800x600 1024x768 1366x768 1920x1080 2560x1440 2560x1600 3840x2160 3440x1440 1200x1920}

missing=()
for c in plymouthd plymouth Xvfb xdotool script python3; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
command -v import >/dev/null 2>&1 || command -v magick >/dev/null 2>&1 || missing+=("ImageMagick's import")
python3 -c 'import PIL' 2>/dev/null || missing+=("python3 Pillow")
x11=$(find /usr/lib /usr/lib64 -path '*plymouth/renderers/x11.so' -print -quit 2>/dev/null)
[[ -n $x11 ]] || missing+=("Plymouth's X11 renderer")
if ((${#missing[@]})); then
    echo "boot_wing_test: missing: ${missing[*]}" >&2
    exit 1
fi
if ((EUID != 0)); then
    echo "boot_wing_test: plymouthd needs root" >&2
    exit 1
fi

out=${BOOT_WING_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/boot-wing.XXXXXX")}
# shellcheck disable=SC2086 # one word per size
PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tests/boot_wing.py" "$out" $SIZES
rc=$?
echo "pictures: $out"
exit "$rc"
