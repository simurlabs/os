#!/usr/bin/env bash
# simurvan:lane arch
# simurvan:exclusive
# The boot screen's passphrase ask (ADR 0328) drawn by Plymouth itself: the
# real simurvan.script and its images in plymouthd, on its X11 renderer in
# an X server of each size (Xvfb), as tests/boot_caps_test.sh runs them,
# with the keymap the initramfs hook writes, the passphrase asked as
# systemd asks it, the screen read back (tests/boot_passphrase.py says what
# each picture must be): the ask's words and the keymap's letters, a wrong
# passphrase, the disk opening until the root is mounted, another disk.
#
#   sudo tests/boot_passphrase_test.sh            (every size)
#   sudo BOOT_PASSPHRASE_SIZES="1920x1080" tests/boot_passphrase_test.sh
#
# Needs what tests/boot_caps_test.sh needs. CI: the Arch job.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
SIZES=${BOOT_PASSPHRASE_SIZES:-1366x768 1920x1080 2560x1440 3840x2160 1200x1920}
INTER=${BOOT_PASSPHRASE_INTER:-/usr/share/fonts/inter/Inter.ttc}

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
    echo "boot_passphrase_test: missing: ${missing[*]}" >&2
    exit 1
fi
if ((EUID != 0)); then
    echo "boot_passphrase_test: plymouthd needs root" >&2
    exit 1
fi

out=${BOOT_PASSPHRASE_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/boot-passphrase.XXXXXX")}
mkdir -p "$out"
if ! cc -Wall -Wextra -Werror -shared -fPIC -o "$out/caps_x11.so" "$ROOT/tests/plymouth/caps_x11.c" -lX11; then
    echo "boot_passphrase_test: tests/plymouth/caps_x11.c did not build" >&2
    exit 1
fi
# shellcheck disable=SC2086 # one word per size
BOOT_CAPS_INTER=$INTER PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tests/boot_passphrase.py" "$out" "$out/caps_x11.so" $SIZES
rc=$?
echo "pictures: $out"
exit "$rc"
