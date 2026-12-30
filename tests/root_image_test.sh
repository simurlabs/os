#!/usr/bin/env bash
# simurvan:lane arch
# ADR 0087 (S1 of ADR 0086): the block image of the new system is built
# the same every time from the same packages, laid out as the install's
# btrfs is, and holds the tree it was made from.
#
# Builds a small root twice (files made in opposite orders, a second
# apart) through iso/root-image.sh exactly as iso/make-image.sh does, and
# holds the two images to one SHA-256; reads one back with btrfs restore.
# Needs btrfs-progs 7.3 or later, a C compiler (CC or cc) and python3;
# INSTALLER is the simurvan-installer binary (default target/debug).
# Writes only to a temporary directory.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER=${INSTALLER:-$ROOT/target/debug/simurvan-installer}
PASS=0 FAIL=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }

empty_dir() { [[ -d $1 && -z $(ls -A -- "$1") ]]; }
# grep reads to the end (no -q): the command is never cut off mid-output.
says_line() { local want=$1; shift; "$@" | grep -xF -- "$want" >/dev/null; }
says_part() { local want=$1; shift; "$@" | grep -F -- "$want" >/dev/null; }

for t in mkfs.btrfs btrfs python3 "${CC:-cc}"; do
    command -v "$t" >/dev/null || { printf 'root_image_test: %s is needed\n' "$t" >&2; exit 1; }
done
[[ -x $INSTALLER ]] || { printf 'root_image_test: no %s (cargo build -p simurvan-installer)\n' "$INSTALLER" >&2; exit 1; }
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT


# What packages' files look like (old, fixed times) and what a build makes
# itself (now): the image's time is the newest build date, 1765000000.
OLD=1700000000 EPOCH=1765000000
make_tree() { # make_tree DIR forward|reverse
    local d=$1 order=$2 i
    local -a files=(usr/bin/simurvan usr/lib/big etc/hostname usr/share/doc/a var/log/pacman.log home/.placeholder)
    [[ $order == reverse ]] && files=(home/.placeholder var/log/pacman.log usr/share/doc/a etc/hostname usr/lib/big usr/bin/simurvan)
    mkdir -p "$d"/{usr/bin,usr/lib,usr/share/doc,etc,var/log,var/cache/pacman/pkg,home,boot,var/lib/pacman/local}
    for f in "${files[@]}"; do
        case $f in
            usr/lib/big) for ((i = 0; i < 40000; i++)); do printf 'line %d of a file that compresses\n' "$i"; done >"$d/$f" ;;
            *) printf '%s\n' "$f" >"$d/$f" ;;
        esac
    done
    # Many names in one directory, made in the tree's order: what a walk
    # in directory order would number differently.
    mkdir -p "$d/usr/share/many"
    if [[ $order == forward ]]; then
        for ((i = 0; i < 200; i++)); do printf '%d\n' "$i" >"$d/usr/share/many/f$i"; done
    else
        for ((i = 199; i >= 0; i--)); do printf '%d\n' "$i" >"$d/usr/share/many/f$i"; done
    fi
    ln -s ../lib/big "$d/usr/bin/big-link"
    ln "$d/usr/share/doc/a" "$d/usr/share/doc/a-hardlink"
    python3 -c 'import os,sys; os.setxattr(sys.argv[1], "user.simurvan", b"kept")' "$d/usr/bin/simurvan"
    printf 'vmlinuz\n' >"$d/boot/vmlinuz-linux"
    for p in a-1-1:$OLD b-2-1:$EPOCH; do
        mkdir -p "$d/var/lib/pacman/local/${p%%:*}"
        printf '%%NAME%%\n%s\n\n%%BUILDDATE%%\n%s\n\n%%INSTALLDATE%%\n%s\n' "${p%%-*}" "${p#*:}" "$EPOCH" >"$d/var/lib/pacman/local/${p%%:*}/desc"
    done
    find "$d" -mindepth 1 ! -path '*/var/lib/pacman/*' -exec touch -h -d "@$OLD" {} +
    # Made by the build: left at the build's own time.
    printf 'cache\n' >"$d/etc/ld.so.cache"
}

shim=$(root_image_shim "$tmp")
ok "the shim builds" test -f "$shim"

make_tree "$tmp/tree1" forward
sleep 1.1
make_tree "$tmp/tree2" reverse
# What the first tree holds, to compare the image against.
(cd "$tmp/tree1" && find . -type f ! -path './boot/*' -exec sha256sum {} + | LC_ALL=C sort -k2) >"$tmp/want.sums"

ok "the first tree is staged" root_image_stage "$tmp/tree1" "$tmp/stage1" "$INSTALLER" "$tmp/aside1"
ok "the second tree is staged" root_image_stage "$tmp/tree2" "$tmp/stage2" "$INSTALLER" "$tmp/aside2"
ok "staging moves, never copies: the tree is gone" test ! -e "$tmp/tree1"
while read -r sv at; do
    ok "$sv is a directory of its own" test -d "$tmp/stage1/$sv"
    [[ $at == / ]] || ok "$at is an empty mount point in @" empty_dir "$tmp/stage1/@$at"
done < <("$INSTALLER" --root-image-layout)
ok "/var/log's files are @log's" test -f "$tmp/stage1/@log/pacman.log"
ok "/home's files are @home's" test -f "$tmp/stage1/@home/.placeholder"
ok "/boot is empty in the image (the ESP's)" empty_dir "$tmp/stage1/@/boot"
ok "/boot's files are put aside" test -f "$tmp/aside1/vmlinuz-linux"
no "staging refuses a stage that is already there" root_image_stage "$tmp/stage2/@" "$tmp/stage1" "$INSTALLER" "$tmp/aside3"
no "staging refuses a tree that is not a root" root_image_stage "$tmp/aside1" "$tmp/stage3" "$INSTALLER" "$tmp/aside3"

# An mkfs.btrfs older than 7.3 ignores SOURCE_DATE_EPOCH and
# DETERMINISTIC_SEED and makes a different image on every build: the build
# refuses it by the version it reports (audit RX-CHK-1). The stand-ins
# report a version and make nothing.
mkdir -p "$tmp/oldbtrfs" "$tmp/newbtrfs"
printf '#!/bin/sh\necho "mkfs.btrfs, part of btrfs-progs v%s"\n' 6.14 >"$tmp/oldbtrfs/mkfs.btrfs"
printf '#!/bin/sh\necho "mkfs.btrfs, part of btrfs-progs v%s"\n' 7.3 >"$tmp/newbtrfs/mkfs.btrfs"
chmod +x "$tmp/oldbtrfs/mkfs.btrfs" "$tmp/newbtrfs/mkfs.btrfs"
# shellcheck disable=SC2016 # the inner bash expands its own arguments
no "an mkfs.btrfs from btrfs-progs 6.14 is refused" env PATH="$tmp/oldbtrfs:$PATH" bash -c 'source "$1" && root_image_build "$2" "$3" "$4" fast "$5"' _ "$ROOT/iso/root-image.sh" "$tmp/stage1" "$tmp/old.btrfs" "$INSTALLER" "$shim"
# shellcheck disable=SC2016 # the inner bash expands its own arguments
ok "one from 7.3 is taken" env PATH="$tmp/newbtrfs:$PATH" bash -c 'source "$1" && root_image_build "$2" "$3" "$4" fast "$5"' _ "$ROOT/iso/root-image.sh" "$tmp/stage1" "$tmp/new.btrfs" "$INSTALLER" "$shim"
ok "the first image is built" root_image_build "$tmp/stage1" "$tmp/one.btrfs" "$INSTALLER" fast "$shim"
ok "the second image is built" root_image_build "$tmp/stage2" "$tmp/two.btrfs" "$INSTALLER" fast "$shim"
one=$(sha256sum <"$tmp/one.btrfs" | cut -d' ' -f1)
two=$(sha256sum <"$tmp/two.btrfs" | cut -d' ' -f1)
ok "the same packages make the same image, byte for byte ($one)" test "$one" = "$two"
ok "the image is whole, labelled simurvan, one subvolume each" root_image_check "$tmp/one.btrfs" "$INSTALLER"
fsid=$(btrfs inspect-internal dump-super "$tmp/one.btrfs" | awk -F'\t+' '$1 == "fsid" {print $2}')
want=$("$INSTALLER" --root-image-mkfs "$tmp/stage1" x fast | awk 'prev == "arg --uuid" {sub(/^arg /, ""); print} {prev = $0}')
ok "its UUID is the one the installer derives ($fsid)" test -n "$fsid" -a "$fsid" = "$want"
ok "the release profile asks for btrfs's highest zstd level" says_line "arg zstd:15" "$INSTALLER" --root-image-mkfs "$tmp/stage1" x release
no "an unknown profile is refused" "$INSTALLER" --root-image-mkfs "$tmp/stage1" x small

# Read back: every file of the tree, the same bytes, where the install
# mounts it; package files keep their time, the build's own take the
# image's; symlinks and extended attributes kept.
mkdir -p "$tmp/back"
ok "btrfs restore reads the image back" btrfs restore -s -m -S -x "$tmp/one.btrfs" "$tmp/back"
(
    cd "$tmp/back/@" || exit 1
    for at in home var/log; do
        sv=$( [[ $at == home ]] && echo @home || echo @log )
        cp -a "../$sv/." "$at/"
    done
    find . -type f ! -path './boot/*' -exec sha256sum {} + | LC_ALL=C sort -k2
) >"$tmp/got.sums"
ok "every file reads back the same" test "$(sha256sum <"$tmp/want.sums")" = "$(sha256sum <"$tmp/got.sums")"
ok "a package's file keeps its time" test "$(stat -c %Y "$tmp/back/@/usr/lib/big")" = "$OLD"
ok "a file the build made takes the image's time" test "$(stat -c %Y "$tmp/back/@/etc/ld.so.cache")" = "$EPOCH"
ok "a symlink stays a symlink" test "$(readlink "$tmp/back/@/usr/bin/big-link")" = "../lib/big"
ok "an extended attribute is kept" python3 -c 'import os,sys; sys.exit(os.getxattr(sys.argv[1], "user.simurvan") != b"kept")' "$tmp/back/@/usr/bin/simurvan"
ok "the data is compressed (zstd)" says_part "compression 3" btrfs inspect-internal dump-tree -t 256 "$tmp/one.btrfs"

# Another package set is another image (and another UUID).
mv "$tmp/stage2/@/var/lib/pacman/local/b-2-1" "$tmp/stage2/@/var/lib/pacman/local/b-2-2"
ok "a third image is built" root_image_build "$tmp/stage2" "$tmp/three.btrfs" "$INSTALLER" fast "$shim"
three=$(btrfs inspect-internal dump-super "$tmp/three.btrfs" | awk -F'\t+' '$1 == "fsid" {print $2}')
ok "other packages give another UUID" test -n "$three" -a "$three" != "$fsid"

# The shim stops mkfs.btrfs rather than let it take the clock.
no "without SOURCE_DATE_EPOCH the shim stops mkfs.btrfs" env -u SOURCE_DATE_EPOCH SIMURVAN_MKFS_SEED=x LD_PRELOAD="$shim" mkfs.btrfs -f -r "$tmp/stage1" "$tmp/four.btrfs"
no "without a seed the shim stops mkfs.btrfs" env -u SIMURVAN_MKFS_SEED SOURCE_DATE_EPOCH=1 LD_PRELOAD="$shim" mkfs.btrfs -f -r "$tmp/stage1" -u rw:@ "$tmp/four.btrfs"

# The check refuses what is not the install's file system.
cp "$tmp/one.btrfs" "$tmp/bad.btrfs"
printf '\xff\xff\xff\xff' | dd of="$tmp/bad.btrfs" bs=1 seek=$((65536 + 300)) conv=notrunc status=none
no "the check refuses a damaged image" root_image_check "$tmp/bad.btrfs" "$INSTALLER"
truncate -s 0 "$tmp/plain.btrfs"
mkfs.btrfs -q -f -L other -r "$tmp/stage1" --shrink "$tmp/plain.btrfs" >/dev/null 2>&1
no "the check refuses another label and no subvolumes" root_image_check "$tmp/plain.btrfs" "$INSTALLER"

# iso/make-image.sh builds it from the image's root with these functions,
# and the ISO builds install what they need.
mi=$ROOT/iso/make-image.sh
ok "make-image.sh stages the image's root" grep -qF "root_image_stage \"\$tgt\"" "$mi"
ok "make-image.sh builds the block image" grep -qF "root_image_build \"\$stage\" \"\$blk\"" "$mi"
ok "make-image.sh checks the block image" grep -qF "root_image_check \"\$blk\"" "$mi"
ok "a fast build makes it twice and refuses two different images" grep -q 'is not the same twice' "$ROOT/iso/make-image.sh"
for wf in iso-e2e.yml iso.yml; do
    ok "$wf installs btrfs-progs for the ISO build" grep -q 'pacman -S --noconfirm --needed archiso base-devel btrfs-progs' "$ROOT/.github/workflows/$wf"
done

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
((FAIL == 0))
