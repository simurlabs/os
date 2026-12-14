#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the stand-ins
# Audit UI-4, ADR 0133: what the user `greeter` writes reaches a person's
# session only checked. bin/session with stand-ins for Hyprland, client-env
# and the theme: the software verdict in /var/lib/simurvan/greeter is used
# only as a small regular file naming this GPU (a FIFO never hangs the
# login, a link or an oversized file is not used); the cover's pictures in
# /run/simurvan/cover reach the shell only as a checked copy in the
# person's runtime directory (a whole binary PPM, 8 bits, of its header's
# size; never a link, FIFO, other format, wrong size or a part- file).
# Then the pacman hook that empties the greeter's caches after every
# transaction, run against a stand-in root: emptied, nothing outside it
# touched through a link.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/system/usr/share/simurvan/bin
HOOK=$ROOT/system/usr/share/libalpm/hooks/90-simurvan-greeter-cache.hook
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bin=$work/bin
mkdir -p "$bin" "$work/home/.config/hypr" "$work/lib" "$work/cover" "$work/run"
: >"$work/home/.config/hypr/hyprland.lua"
printf '#!/bin/sh\n[ "$1" = --gpu ] && { echo "virtio-pci 0x1af4:0x1050"; exit 0; }\nexit 0\n' >"$bin/client-env"
cat >"$bin/Hyprland" <<'S'
#!/usr/bin/env bash
env | sort >"$WORK/hyprland-env"
S
printf '#!/bin/sh\nexit 0\n' >"$bin/leave-frame"
# systemd-cat: runs the command after --.
cat >"$bin/systemd-cat" <<'S'
#!/usr/bin/env bash
while (($#)); do [[ $1 == -- ]] && { shift; exec "$@"; }; shift; done
cat >/dev/null
S
chmod +x "$bin"/*
GPU='virtio-pci 0x1af4:0x1050'

# session: bin/session with the stand-ins; at most 10 s (a hang fails).
session() {
    rm -f -- "$work/hyprland-env"
    env -i PATH="$bin:/usr/bin:/bin" WORK="$work" HOME="$work/home" SIMURVAN_SYS="$work/sys" \
        SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" \
        SIMURVAN_SETUP_USER_CMD=/bin/true SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" \
        SIMURVAN_COVER_SRC="$work/cover" XDG_RUNTIME_DIR="$work/run" \
        timeout 10 bash "$B/session" >/dev/null 2>&1
}
started() { test -s "$work/hyprland-env"; }
software() { grep -qx 'SIMURVAN_CLIENT_SOFTWARE=1' "$work/hyprland-env"; }

# ---- the software verdict
echo "$GPU" >"$work/lib/software"
session
check "a verdict for this GPU forces software (as before)" software
rm -f -- "$work/lib/software"
mkfifo "$work/lib/software"
session
check "a FIFO in its place never hangs the login" started
check "... and forces nothing" bash -c '! grep -qx SIMURVAN_CLIENT_SOFTWARE=1 "$1"' _ "$work/hyprland-env"
rm -f -- "$work/lib/software"
echo "$GPU" >"$work/elsewhere"
ln -s "$work/elsewhere" "$work/lib/software"
session
check "a link in its place is not followed" bash -c '! grep -qx SIMURVAN_CLIENT_SOFTWARE=1 "$1"' _ "$work/hyprland-env"
rm -f -- "$work/lib/software"
{ echo "$GPU"; head -c 8192 /dev/zero | tr '\0' x; } >"$work/lib/software"
session
check "a verdict over 4 KiB is not used" bash -c '! grep -qx SIMURVAN_CLIENT_SOFTWARE=1 "$1"' _ "$work/hyprland-env"
rm -f -- "$work/lib/software"

# ---- the cover's pictures
ppm() { # ppm FILE W H [EXTRA_BYTES]: a binary PPM, its pixels 0x0a (a dark grey)
    { printf 'P6\n%d %d\n255\n' "$2" "$3"; head -c $(($2 * $3 * 3 + ${4:-0})) /dev/zero | tr '\0' '\n'; } >"$1"
}
K=1280x800-s1-4c0d6d63aaea
ppm "$work/cover/cover-$K.ppm" 1280 800
ppm "$work/cover/strip-$K.ppm" 400 1
ppm "$work/cover/cover-short.ppm" 64 64 -1
ppm "$work/cover/cover-long.ppm" 64 64 7
ppm "$work/cover/cover-huge.ppm" 20000 1
{ printf 'P5\n4 4\n255\n'; head -c 16 /dev/zero; } >"$work/cover/cover-gray.ppm"
{ printf 'P6\n4 4\n65535\n'; head -c 96 /dev/zero; } >"$work/cover/cover-deep.ppm"
printf '\x89PNG\r\n\x1a\n' >"$work/cover/cover-png.ppm"
ppm "$work/cover/part-cover-$K.ppm" 4 4
ppm "$work/elsewhere.ppm" 4 4
ln -s "$work/elsewhere.ppm" "$work/cover/cover-link.ppm"
mkfifo "$work/cover/strip-fifo.ppm"
session
dir=$(sed -n 's/^SIMURVAN_COVER_DIR=//p' "$work/hyprland-env")
check "the shell reads the pictures from the person's runtime directory" test "$dir" = "$work/run/simurvan-cover"
check "... a directory only they can read" test "$(stat -c %a -- "$dir" 2>/dev/null)" = 700
check "a whole picture is copied, byte for byte" cmp -s -- "$work/cover/cover-$K.ppm" "$dir/cover-$K.ppm"
check "... and its strip" cmp -s -- "$work/cover/strip-$K.ppm" "$dir/strip-$K.ppm"
got=$([[ -d $dir ]] && find "$dir" -mindepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' ')
check "nothing else: no short, long, oversized, gray, 16-bit, PNG, part-, link or FIFO ($got)" \
    test "$got" = "cover-$K.ppm strip-$K.ppm "
check "a FIFO among them never hangs the login" started
# A directory filled with pictures (audit RX-UI-8): 2000 whole ones took
# about 37 s before Hyprland. At most 16 are taken, in at most 3 s.
for i in $(seq -w 1 2000); do printf 'P6\n1 1\n255\n\n\n\n' >"$work/cover/cover-a$i.ppm"; done
start=$SECONDS
session
check "2000 pictures never hold up the login (in $((SECONDS - start)) s)" bash -c '[[ -s $1 ]] && (($2 <= 6))' _ "$work/hyprland-env" "$((SECONDS - start))"
check "... and at most 16 are taken" bash -c '(($(find "$1" -mindepth 1 | wc -l) <= 16))' _ "$work/run/simurvan-cover"
rm -f -- "$work"/cover/cover-a*.ppm
# No runtime directory: a new private one, never the greeter's.
rm -f -- "$work/hyprland-env"
env -i PATH="$bin:/usr/bin:/bin" WORK="$work" HOME="$work/home" SIMURVAN_SYS="$work/sys" \
    SIMURVAN_GREETER_LIB="$work/lib" SIMURVAN_CLIENT_ENV_CMD="$bin/client-env" \
    SIMURVAN_SETUP_USER_CMD=/bin/true SIMURVAN_LEAVE_FRAME_CMD="$bin/leave-frame" \
    SIMURVAN_COVER_SRC="$work/cover" TMPDIR="$work/tmp" bash -c 'mkdir -p "$TMPDIR"; timeout 10 bash "$1"' _ "$B/session" >/dev/null 2>&1
dir=$(sed -n 's/^SIMURVAN_COVER_DIR=//p' "$work/hyprland-env")
check "without a runtime directory: a private one, never the greeter's ($dir)" \
    bash -c '[[ $1 == "$2"/simurvan-cover.* && $(stat -c %a -- "$1") == 700 ]] && cmp -s -- "$3" "$1/${3##*/}"' _ "$dir" "$work/tmp" "$work/cover/cover-$K.ppm"

# ---- the pacman hook
exec_line=$(sed -n 's/^Exec = //p' "$HOOK")
check "the hook runs after every package transaction" bash -c 'grep -qx "Target = \*" "$1" && grep -qx "When = PostTransaction" "$1" && [ "$(grep -c "^Operation = " "$1")" -eq 3 ]' _ "$HOOK"
check "it empties the greeter's caches and its software verdict (ADR 0159)" \
    test "$exec_line" = "/usr/bin/rm -rf --one-file-system /var/lib/simurvan/greeter/cache /var/lib/simurvan/greeter/software /var/lib/simurvan/greeter/drew-nothing"
r=$work/root
mkdir -p "$r/var/lib/simurvan/greeter/cache/qmlcache" "$r/etc"
echo kept >"$r/etc/keep"
echo old >"$r/var/lib/simurvan/greeter/cache/qmlcache/Greeter.qmlc"
ln -s "$r/etc" "$r/var/lib/simurvan/greeter/cache/qmlcache/etc"
echo software >"$r/var/lib/simurvan/greeter/software"
echo gpu >"$r/var/lib/simurvan/greeter/drew-nothing"
echo gpu >"$r/var/lib/simurvan/greeter/cache-gpu"
read -ra argv <<<"${exec_line//\/var\//$r/var/}"
"${argv[@]#/usr/bin/}"
check "... the cache is gone" test ! -e "$r/var/lib/simurvan/greeter/cache"
check "... a link inside it is not followed" test "$(cat "$r/etc/keep")" = kept
check "... the software verdict and a retry still due are gone (ADR 0159)" \
    test ! -e "$r/var/lib/simurvan/greeter/software" -a ! -e "$r/var/lib/simurvan/greeter/drew-nothing"
check "... the rest of the greeter's directory is untouched" test "$(cat "$r/var/lib/simurvan/greeter/cache-gpu")" = gpu
mkdir -p "$r/var/lib/simurvan/greeter"
rm -rf -- "$r/var/lib/simurvan/greeter/cache"
ln -s "$r/etc" "$r/var/lib/simurvan/greeter/cache"
"${argv[@]#/usr/bin/}"
check "a link in the cache's place: the link goes, not what it names" bash -c '[ ! -e "$1" ] && [ ! -L "$1" ] && [ "$(cat "$2")" = kept ]' _ "$r/var/lib/simurvan/greeter/cache" "$r/etc/keep"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
