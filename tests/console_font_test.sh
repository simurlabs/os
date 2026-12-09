#!/usr/bin/env bash
# Simurvan's console font (packaging/console-font, ADR none: a packaging
# detail): the shipped fonts are what make.py makes from the pinned
# Terminus, they hold every non-ASCII character the installer draws, and
# /usr/share/simurvan/bin/console-font picks the size for the screen and keeps
# the owner's own FONT=.
#   TERMINUS_PKG=path/to/terminus-font.pkg.tar.zst   skip the download
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
CF=$ROOT/system/usr/share/simurvan/bin/console-font
FONTS=$ROOT/system/usr/share/simurvan/fonts
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# 1. The shipped fonts are make.py's output, byte for byte.
if python3 "$ROOT/packaging/console-font/make.py" "$work/made" ${TERMINUS_PKG:+"$TERMINUS_PKG"}; then
    for f in 16 20 24 28 32; do
        check "simurvan-$f is make.py's output" cmp -s "$work/made/simurvan-$f.psf.gz" "$FONTS/simurvan-$f.psf.gz"
    done
else
    check "make.py runs" false
fi

# 2. Every non-ASCII character the installer draws is in every font.
check "the installer's characters are in every font" python3 - "$ROOT" "$FONTS" <<'PY'
import glob, re, sys
sys.path.insert(0, sys.argv[1] + "/packaging/console-font")
from make import load
want = set()
src = sys.argv[1] + "/crates/simurvan-installer/src"
for p in glob.glob(src + "/**/*.rs", recursive=True) + glob.glob(src + "/**/*.txt", recursive=True):
    s = open(p, encoding="utf-8").read()
    want |= {ord(c) for c in s if ord(c) > 0x7E}
    want |= {int(h, 16) for h in re.findall(r"\\u\{([0-9A-Fa-f]+)\}", s)}
# Control characters are never drawn: a test may write one (\u{1b}) to
# check the installer drops it.
want = {c for c in want if c >= 0x20 and not 0x7F <= c <= 0x9F}
bad = 0
for p in sorted(glob.glob(sys.argv[2] + "/simurvan-*.psf.gz")):
    _, _, _, uni = load(open(p, "rb").read())
    have = {e[0] for es in uni for e in es if len(e) == 1}
    miss = sorted(want - have)
    if miss:
        bad = 1
        print(p, "lacks", " ".join(f"U+{c:04X}" for c in miss))
sys.exit(bad)
PY

# 3. The size for the screen, and the owner's own font kept.
fake() { # fake <w,h>: a /sys with that framebuffer and a root with the fonts
    rm -rf -- "$work/sys" "$work/root"
    mkdir -p "$work/sys/class/graphics/fb0" "$work/root/etc" "$work/root/usr/share/kbd"
    printf '%s\n' "$1" >"$work/sys/class/graphics/fb0/virtual_size"
    cp -r -- "$FONTS" "$work/root/usr/share/kbd/consolefonts"
}
pick() { fake "$1"; SIMURVAN_SYS=$work/sys SIMURVAN_ROOT=$work/root bash "$CF" --print; }
check "1280x800 (the VM) takes 16" test "$(pick 1280,800)" = simurvan-16
check "1366x768 takes 16" test "$(pick 1366,768)" = simurvan-16
check "1920x1080 takes 24" test "$(pick 1920,1080)" = simurvan-24
check "2560x1600 takes 32" test "$(pick 2560,1600)" = simurvan-32
check "3840x2160 takes 32" test "$(pick 3840,2160)" = simurvan-32
check "640x480 takes 16" test "$(pick 640,480)" = simurvan-16

fake 1920,1080
printf 'KEYMAP=de\n' >"$work/root/etc/vconsole.conf"
SIMURVAN_SYS=$work/sys SIMURVAN_ROOT=$work/root bash "$CF"
check "FONT= added, KEYMAP kept" test "$(cat "$work/root/etc/vconsole.conf")" = $'KEYMAP=de\nFONT=simurvan-24'
printf '%s\n' 3840,2160 >"$work/sys/class/graphics/fb0/virtual_size"
SIMURVAN_SYS=$work/sys SIMURVAN_ROOT=$work/root bash "$CF"
check "a new screen moves its own font" test "$(cat "$work/root/etc/vconsole.conf")" = $'KEYMAP=de\nFONT=simurvan-32'
printf 'KEYMAP=de\nFONT=ter-v32n\n' >"$work/root/etc/vconsole.conf"
SIMURVAN_SYS=$work/sys SIMURVAN_ROOT=$work/root bash "$CF"
check "the owner's own FONT= is kept" test "$(cat "$work/root/etc/vconsole.conf")" = $'KEYMAP=de\nFONT=ter-v32n'
rm -f -- "$work/sys/class/graphics/fb0/virtual_size" "$work/root/etc/vconsole.conf"
SIMURVAN_SYS=$work/sys SIMURVAN_ROOT=$work/root bash "$CF"
check "no framebuffer: nothing written" test ! -e "$work/root/etc/vconsole.conf"

echo "console font: $PASS passed, $FAIL failed"
((FAIL == 0))
