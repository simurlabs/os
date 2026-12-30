#!/usr/bin/env bash
# simurvan:lane root
# ADR 0089 (S1c of ADR 0086): the live system boots from the same block
# image the install writes, so the medium carries the root once. What a VM
# shows (the ISO E2E: the live root is the image, step 7 takes the block
# path) tied here to checks that need no VM:
#
# 1. The ADR: what it decides, the measured sizes it rests on, no install
#    time claimed; indexed, in the changelog and docs/ISO.md; the merged
#    ADRs 0087 and 0088 not edited.
# 2. iso/live-layer.py on two small trees: a file the image shows as it is
#    leaves the layer, anything else stays (content, mode, owner, type, a
#    hard link, a name mksquashfs cannot take safely); what only the image
#    has is hidden by one whiteout at its highest path; a whiteout it cannot
#    write stops it (the build then keeps the whole live root).
# 3. With mksquashfs: the layer as the build makes it (live_layer_build):
#    whiteouts are character devices 0:0, the files left to the image are
#    not in it. As root with squashfs and overlayfs: the layer mounted over
#    the image tree, as the live initramfs stacks it, shows exactly the
#    live root, file by file (names, types, modes, owners, sizes, links,
#    SHA-256). Skipped, and said, without them.
# 4. The live initramfs's handler (hooks/simurvan-medium), run in dash and
#    busybox ash against stand-ins: with the marker it loop-mounts the
#    layer and root.btrfs read-only (its subvolume) and the overlay of the
#    two, copies nothing to RAM unless copytoram=y, and writes what the
#    root stands on; without it archiso's handler runs as before; a wrong
#    marker or a missing image is a rescue shell, never a half root.
# 5. iso/root-image.sh: root_image_carry's release bound (2048 MiB less
#    the margin, kept for the block image when the ISO's own check became
#    an 8 GiB cap, ADR 0089 amended 2026-12-18) and, unchanged, its fast
#    one; root_image_used.
# 6. The wiring: make-image.sh carries the image and the layer together or
#    neither, builds the layer only when it could fit, measures outside
#    $(( )); build.sh checks one copy of the root on the medium; the
#    installer reads the shared files from the live root then; the
#    initramfs has btrfs and overlay; the E2E asserts the live root is the
#    image and step 7 took the block path.
#
# Writes only to a temporary directory (and, for 3, mounts it undoes).
# shellcheck disable=SC2016  # $ in grep patterns and inner bash -c is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0089-*.md" 2>/dev/null | sort | head -1)
HOOK=$ROOT/iso/profile/airootfs/etc/initcpio/hooks/simurvan-medium
PASS=0 FAIL=0 SKIP=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }
tmp=$(mktemp -d)
mounted=()
cleanup() {
    local i
    for ((i = ${#mounted[@]} - 1; i >= 0; i--)); do umount "${mounted[i]}" 2>/dev/null; done
    rm -rf -- "$tmp"
}
trap cleanup EXIT

# 1. The ADR.
ok "the ADR exists" test -n "$A"
[[ -n $A ]] || { printf '%s passed, %s failed\n' "$PASS" "$((FAIL + 1))"; exit 1; }
ok "it is proposed" grep -q '^- Status: proposed' "$A"
ok "it is S1c of ADR 0086 and builds on 0087 and 0088" bash -c "grep -q 'S1c of \[0086\]' '$A' && grep -q '\[0087\]' '$A' && grep -q '\[0088\]' '$A'"
ok "it names the run whose sizes it rests on" grep -q '48755938139' "$A"
ok "it gives the measured block image (3229 MiB) and live root (1203 MiB)" bash -c "grep -q '3229 MiB' '$A' && grep -q '1203 MiB' '$A'"
ok "it says VM, not hardware" grep -q 'not real hardware' "$A"
ok "it names the marker on the medium" grep -q 'airootfs.layer' "$A"
ok "it decides copytoram" grep -q 'copytoram' "$A"
ok "it weighs the medium check" grep -qi 'medium check' "$A"
ok "it says what S1d removes, and that nothing of it is removed here" grep -q 'S1d' "$A"
no "it claims no measured install time of its own" grep -qE 'installs? in [0-9.]+ ?s\b' "$A"
ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
ok "the changelog has it after 0.0.1" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.0\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0089'"
ok "docs/ISO.md says how the live root is made" grep -q 'ADR 0089' "$ROOT/docs/ISO.md"
ok "ADR 0088 is not edited in place" bash -c "grep -q '^- Status: proposed (2026-12-11)' '$ROOT/docs/adr/0088-step-7-writes-the-block-image.md' && grep -q 'A release ISO does not carry it' '$ROOT/docs/adr/0088-step-7-writes-the-block-image.md'"
ok "ADR 0087 is not edited in place" grep -q 'the same twice; not on the medium' "$ROOT/docs/adr/0087-the-new-system-is-one-block-image.md"

# 2. The layer's lists (iso/live-layer.py).
L=$tmp/live I=$tmp/image O=$tmp/out
mkdir -p "$L/usr/bin" "$L/etc" "$L/var/lib/live-only" "$L/opt" "$I/usr/bin" "$I/etc" "$I/srv/data/deep" "$I/opt/real-dir" "$I/home"
printf 'same\n' >"$L/usr/bin/same"; printf 'same\n' >"$I/usr/bin/same"
printf 'abc\n' >"$L/usr/bin/content"; printf 'abd\n' >"$I/usr/bin/content"
printf 'mode\n' >"$L/usr/bin/mode"; printf 'mode\n' >"$I/usr/bin/mode"; chmod 755 "$L/usr/bin/mode"; chmod 644 "$I/usr/bin/mode"
printf 'live\n' >"$L/var/lib/live-only/x"
printf 'os\n' >"$L/etc/os-release"; printf 'installed\n' >"$I/etc/os-release"
printf 'gone\n' >"$I/etc/image-only"
printf 'deep\n' >"$I/srv/data/deep/file"
ln -s same "$L/usr/bin/link"; ln -s same "$I/usr/bin/link"
ln -s other "$L/usr/bin/link2"; ln -s same "$I/usr/bin/link2"
ln -s /usr "$L/opt/real-dir"   # a link in the live root where the image has a directory
printf 'sp\n' >"$L/usr/bin/a name"; printf 'sp\n' >"$I/usr/bin/a name"
printf 'hl\n' >"$L/usr/bin/hard1"; ln "$L/usr/bin/hard1" "$L/usr/bin/hard2"
printf 'hl\n' >"$I/usr/bin/hard1"   # the image lacks hard2: both names stay
mkdir -p "$L/home"
python3 "$ROOT/iso/live-layer.py" "$L" "$I" "$O" >"$tmp/counts" 2>&1
rc=$?
ok "live-layer.py runs on two trees" test "$rc" = 0
from=$O/from-image.list ex=$O/exclude.list wo=$O/whiteout.pseudo
ok "a file the image shows as it is leaves the layer" grep -qx 'usr/bin/same' "$from"
ok "and is excluded from the squashfs" grep -qx 'usr/bin/same' "$ex"
ok "so is an equal symbolic link" grep -qx 'usr/bin/link' "$from"
no "a file with other bytes stays" grep -qx 'usr/bin/content' "$from"
no "a file with another mode stays" grep -qx 'usr/bin/mode' "$from"
no "a file only the live system has stays" grep -qx 'var/lib/live-only/x' "$from"
no "the live identity stays (os-release differs)" grep -qx 'etc/os-release' "$from"
no "a link to elsewhere stays" grep -qx 'usr/bin/link2' "$from"
no "a name mksquashfs cannot take safely stays" grep -qF 'a name' "$from"
no "a hard link stays when one of its names is not in the image" grep -qx 'usr/bin/hard1' "$from"
no "nor is a directory ever left out" grep -qx 'usr/bin' "$from"
ok "what only the image has is hidden" grep -qx 'etc/image-only c 0000 0 0 0 0' "$wo"
ok "a directory only the image has, by one whiteout at its top" grep -qx 'srv c 0000 0 0 0 0' "$wo"
no "not again below it" grep -q '^srv/' "$wo"
no "a live link over an image directory needs no whiteout" grep -q '^opt/real-dir ' "$wo"
no "a directory both have is never hidden" grep -qE '^(home|etc|usr) ' "$wo"
ok "it says what it did" grep -qE '^[0-9]+ files \([0-9]+ MiB\) read from the image, [0-9]+ MiB of files kept in the layer \(1 for their names\), 2 paths of the image hidden$' "$tmp/counts"
if command -v setfattr >/dev/null && setfattr -n user.simurvan -v 1 "$L/usr/bin/same" 2>/dev/null; then
    python3 "$ROOT/iso/live-layer.py" "$L" "$I" "$tmp/out-x" >/dev/null 2>&1
    no "a file with other extended attributes stays" grep -qx 'usr/bin/same' "$tmp/out-x/from-image.list"
    setfattr -x user.simurvan "$L/usr/bin/same"
else
    skip "extended attributes: setfattr missing or this file system takes no user.* attributes"
fi
mkdir -p "$tmp/bad-image/usr" "$tmp/bad-live/usr"
printf 'x\n' >"$tmp/bad-image/usr/odd name"
rc=0; python3 "$ROOT/iso/live-layer.py" "$tmp/bad-live" "$tmp/bad-image" "$tmp/out-bad" >/dev/null 2>&1 || rc=$?
ok "a whiteout it cannot write stops it (exit 1): the live root would not be exact" test "$rc" = 1
rc=0; python3 "$ROOT/iso/live-layer.py" "$L" >/dev/null 2>&1 || rc=$?
ok "a wrong call is exit 2" test "$rc" = 2
rc=0; python3 "$ROOT/iso/live-layer.py" "$tmp/nothing" "$I" "$tmp/o2" >/dev/null 2>&1 || rc=$?
ok "a tree that is no root is exit 2" test "$rc" = 2

# 3. The layer as the build makes it, and stacked as the initramfs stacks it.
# shellcheck source=../iso/compression.sh
source "$ROOT/iso/compression.sh"
# shellcheck source=../iso/live-root.sh
source "$ROOT/iso/live-root.sh"
iso_compression fast
if command -v mksquashfs >/dev/null && command -v unsquashfs >/dev/null; then
    ok "live_layer_build writes the layer" live_layer_build "$L" "$I" "$tmp/w" "$tmp/layer.sfs"
    lls=$(unsquashfs -lls "$tmp/layer.sfs" 2>/dev/null)
    ok "the whiteouts are character devices 0:0" bash -c 'grep -qE "^c.* 0, +0 .* squashfs-root/etc/image-only$" <<<"$1" && grep -qE "^c.* 0, +0 .* squashfs-root/srv$" <<<"$1"' _ "$lls"
    no "a file left to the image is not in the layer" grep -q ' squashfs-root/usr/bin/same$' <<<"$lls"
    ok "a file the live system has its own way is" grep -q ' squashfs-root/usr/bin/content$' <<<"$lls"
    ok "every directory of the live root is" grep -qE '^d.* squashfs-root/var/lib/live-only$' <<<"$lls"
    ok "compressed as the profile says" bash -c '[[ $(unsquashfs -s "$1" | awk "\$1 == \"Compression\" {print \$2}") == zstd ]]' _ "$tmp/layer.sfs"
    ok "live_cat reads a file from the layer" test "$(live_cat "$tmp/layer.sfs" "$L" "$tmp/w/live-layer/from-image.list" usr/bin/content)" = abc
    ok "and one left to the image from the build's live root" test "$(live_cat "$tmp/layer.sfs" "$L" "$tmp/w/live-layer/from-image.list" usr/bin/same)" = same
    no "and nothing hidden" live_cat "$tmp/layer.sfs" "$L" "$tmp/w/live-layer/from-image.list" etc/image-only
    ok "live_lls gives the mode of a file left to the image" bash -c 'source "$1/iso/live-root.sh"; live_lls "$2" "$3" "$4" usr/bin/same | grep -qE "^-rw-r--r-- .* squashfs-root/usr/bin/same$"' _ "$ROOT" "$tmp/layer.sfs" "$L" "$tmp/w/live-layer/from-image.list"
    # A symlink's -lls line ends in " -> TARGET": live_lls finds it all the
    # same (usr/bin/python3, the Build the ISO job on PR #191).
    mkdir -p "$tmp/ln/usr/bin" && printf 'py\n' >"$tmp/ln/usr/bin/python3.14" && ln -s python3.14 "$tmp/ln/usr/bin/python3"
    mksquashfs "$tmp/ln" "$tmp/ln.sfs" -noappend -no-progress -quiet >/dev/null 2>&1
    ok "live_lls finds a symlink in the layer, its target cut" bash -c 'source "$1/iso/live-root.sh"; live_lls "$2" /nonexistent /dev/null usr/bin/python3 | grep -qE "^l.* squashfs-root/usr/bin/python3$"' _ "$ROOT" "$tmp/ln.sfs"
    no "and a path that is only a prefix of a symlink's is not found" bash -c 'source "$1/iso/live-root.sh"; live_lls "$2" /nonexistent /dev/null usr/bin/python' _ "$ROOT" "$tmp/ln.sfs"
    # Stacked: needs root, squashfs and overlayfs.
    S=$tmp/stack
    mkdir -p "$S/layer" "$S/rw" "$S/root"
    if ((EUID == 0)) && mount -t squashfs -o loop,ro "$tmp/layer.sfs" "$S/layer" 2>/dev/null; then
        mounted+=("$S/layer")
        if mount -t tmpfs tmpfs "$S/rw" && mkdir -p "$S/rw/upper" "$S/rw/work" && mounted+=("$S/rw") &&
            mount -t overlay -o "lowerdir=$S/layer:$I,upperdir=$S/rw/upper,workdir=$S/rw/work" airootfs "$S/root" 2>/dev/null; then
            mounted+=("$S/root")
            view() { (cd "$1" && find . -mindepth 1 \( -type d -printf '%P d %m %U %G\n' \) -o \( ! -type d -printf '%P %y %m %U %G %s %l\n' \) | LC_ALL=C sort); }
            sums() { (cd "$1" && find . -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 -r sha256sum); }
            ok "the stack shows exactly the live root: every name, type, mode, owner, size, link" \
                test "$(view "$S/root")" = "$(view "$L")"
            ok "and every file's SHA-256" test "$(sums "$S/root")" = "$(sums "$L")"
            ok "what only the image had is hidden" test ! -e "$S/root/srv"
            ok "a file left to the image is read from it" test "$(cat "$S/root/usr/bin/same")" = same
        else
            skip "stack: overlayfs does not mount here"
        fi
    else
        skip "stack: not root, or squashfs does not mount here (an unprivileged container)"
    fi
else
    skip "layer: no mksquashfs/unsquashfs (squashfs-tools)"
fi

# 4. The live initramfs's handler, against stand-ins.
# run_handler SHELL CASE: sources the hook with stand-ins under SM_ROOT
# and runs the handler; prints what was called.
mk_medium() { # mk_medium DIR MARKER(yes/no/bad) IMAGE(yes/no)
    local d=$1/run/archiso/bootmnt
    rm -rf -- "$1"
    mkdir -p "$d/arch/x86_64" "$d/simurvan/image"
    printf 'layer' >"$d/arch/x86_64/airootfs.sfs"
    [[ $3 == yes ]] && printf 'image' >"$d/simurvan/image/root.btrfs"
    case $2 in
        yes) printf 'simurvan/image/root.btrfs @\n' >"$d/arch/x86_64/airootfs.layer" ;;
        bad) printf '/etc/passwd @\n' >"$d/arch/x86_64/airootfs.layer" ;;
    esac
}
run_handler() { # run_handler SHELL DIR COPYTORAM
    "$1" -c '
        SM_ROOT=$2 copytoram=$3 copytoram_size=75% cow_spacesize=256M cow_directory=persistent_X/x86_64 cow_device= cow_flags=defaults
        archisobasedir=arch arch=x86_64 archisodevice=/dev/sr0 archisosearchfilename= n=0
        log() { printf "%s\n" "$*" >>"$SM_ROOT/calls"; }
        msg() { :; }
        mountpoint() { return 0; }
        _mnt_dev() { log "_mnt_dev $*"; }
        _search_for_archisodevice() { log "search"; }
        archiso_mount_handler() { log "ARCHISO $*"; }
        launch_interactive_shell() { log "SHELL"; }
        modprobe() { :; }
        losetup() { n=$(($(cat "$SM_ROOT/loops" 2>/dev/null || echo 0) + 1)); echo "$n" >"$SM_ROOT/loops"; log "losetup $*"; echo "/dev/loop$n"; }
        mount() { log "mount $*"; }
        umount() { log "umount $*"; }
        rmdir() { log "rmdir $*"; }
        cp() { log "cp $*"; }
        . "$1"
        simurvan_live_mount_handler /new_root
        cat "$SM_ROOT/calls"
        [ -f "$SM_ROOT/run/simurvan/live-root" ] && echo "LIVE-ROOT $(cat "$SM_ROOT/run/simurvan/live-root")"
        :' _ "$HOOK" "$2" "$3"
}
shells=(dash)
command -v busybox >/dev/null && shells+=("busybox ash")
for sh in "${shells[@]}"; do
    read -r -a shc <<<"$sh"
    if ! command -v "${shc[0]}" >/dev/null; then
        skip "the handler in $sh: not installed"
        continue
    fi
    if [[ ${#shc[@]} -gt 1 ]]; then
        printf '#!/bin/sh\nexec %s "$@"\n' "$sh" >"$tmp/shwrap"
        chmod +x "$tmp/shwrap"
        run=$tmp/shwrap
    else
        run=${shc[0]}
    fi
    M=$tmp/m
    mk_medium "$M" yes yes
    out=$(run_handler "$run" "$M" auto 2>&1)
    B=$M/run/archiso/bootmnt
    ok "[$sh] with the marker: the layer is loop-mounted read-only" grep -qxF "losetup --find --show --read-only -- $B/arch/x86_64/airootfs.sfs" <<<"$out"
    ok "[$sh] as squashfs, read-only" grep -qxF "mount --mkdir -o x-initrd.mount -r -t squashfs /dev/loop1 $M/run/archiso/airootfs" <<<"$out"
    ok "[$sh] root.btrfs is loop-mounted read-only" grep -qxF "losetup --find --show --read-only -- $B/simurvan/image/root.btrfs" <<<"$out"
    ok "[$sh] as btrfs, read-only, its subvolume @" grep -qxF "mount --mkdir -o x-initrd.mount,ro,subvol=@ -t btrfs /dev/loop2 $M/run/simurvan/image-root" <<<"$out"
    ok "[$sh] the live root is the layer over the image, a tmpfs over both" \
        grep -qxF "mount -t overlay -o x-initrd.mount,lowerdir=$M/run/archiso/airootfs:$M/run/simurvan/image-root,upperdir=$M/run/archiso/cowspace/persistent_X/x86_64/upperdir,workdir=$M/run/archiso/cowspace/persistent_X/x86_64/workdir airootfs /new_root/" <<<"$out"
    ok "[$sh] in that order: layer, image, overlay" bash -c 'a=$(grep -n "t squashfs" <<<"$1" | cut -d: -f1); b=$(grep -n "t btrfs" <<<"$1" | cut -d: -f1); c=$(grep -n "t overlay" <<<"$1" | cut -d: -f1); [[ -n $a && -n $b && -n $c ]] && ((a < b && b < c))' _ "$out"
    no "[$sh] archiso's own handler does not run" grep -q '^ARCHISO' <<<"$out"
    no "[$sh] nothing is copied to RAM by default (copytoram auto)" grep -q '^cp ' <<<"$out"
    no "[$sh] the medium stays mounted" grep -q '^umount' <<<"$out"
    no "[$sh] no rescue shell" grep -q '^SHELL' <<<"$out"
    ok "[$sh] it says what the root stands on" grep -qx 'LIVE-ROOT /run/archiso/bootmnt/simurvan/image/root.btrfs @ /dev/loop2' <<<"$out"
    out=$(run_handler "$run" "$M" y 2>&1)
    ok "[$sh] copytoram=y copies the layer and the image" bash -c 'grep -q "^cp -- .*/airootfs.sfs .*/copytoram/airootfs.sfs$" <<<"$1" && grep -q "^cp -- .*/root.btrfs .*/copytoram/root.btrfs$" <<<"$1"' _ "$out"
    ok "[$sh] and mounts the copies" grep -qxF "losetup --find --show --read-only -- $M/run/archiso/copytoram/root.btrfs" <<<"$out"
    ok "[$sh] then lets the medium go" grep -qxF "umount -d $B" <<<"$out"
    mk_medium "$M" no no
    out=$(run_handler "$run" "$M" auto 2>&1)
    ok "[$sh] without the marker archiso's handler mounts the whole live root" grep -qx 'ARCHISO /new_root' <<<"$out"
    no "[$sh] and nothing of btrfs" grep -q 'btrfs' <<<"$out"
    mk_medium "$M" bad yes
    out=$(run_handler "$run" "$M" auto 2>&1)
    ok "[$sh] a marker naming a path outside the medium is a rescue shell" grep -qx 'SHELL' <<<"$out"
    no "[$sh] with nothing mounted" grep -q '^mount' <<<"$out"
    mk_medium "$M" yes no
    out=$(run_handler "$run" "$M" auto 2>&1)
    ok "[$sh] a marker without its image is a rescue shell" grep -qx 'SHELL' <<<"$out"
    no "[$sh] with nothing mounted" grep -q '^mount' <<<"$out"
    hook_mode() { "$run" -c 'mount_handler=archiso_mount_handler archisosearchuuid=$2; modprobe() { :; }; . "$1"; run_hook; echo "$mount_handler"' _ "$HOOK" "$1"; }
    ok "[$sh] run_hook with the ISO's UUID: the medium search, then the live root" test "$(hook_mode 2026-12-11-00-00-00-00)" = simurvan_medium_mount_handler
    ok "[$sh] without it: the live root handler still (no airootfs.sfs alone as a whole root)" test "$(hook_mode '')" = simurvan_live_mount_handler
done
ok "the medium search hands what it found to the live root handler" grep -qE '^ +simurvan_live_mount_handler "\$@"$' "$HOOK"
ok "the hook parses in dash" dash -n "$HOOK"

# 5. Whether the medium carries it.
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
MiB=$((1 << 20))
carry() { root_image_carry "$@" >/dev/null 2>&1; }
ok "release: 1500 + 300 MiB (+64) under 2048 - 100 is carried" carry release $((1500 * MiB)) $((300 * MiB)) 100
no "release: 1600 + 300 MiB (+64) over 2048 - 100 is not" carry release $((1600 * MiB)) $((300 * MiB)) 100
no "release without a margin: never, as before S1c" carry release 1 1
rc=0; root_image_carry release 1 1 x >/dev/null 2>&1 || rc=$?
ok "a release margin that is no number is a wrong call (2)" test "$rc" = 2
ok "fast: unchanged, 2000 + 800 MiB is carried" carry fast $((2000 * MiB)) $((800 * MiB)) 100
no "fast: unchanged, 2126 + 1600 MiB is not" carry fast $((2126 * MiB)) $((1600 * MiB)) 100
ok "the release verdict names the limit and the margin" bash -c "source '$ROOT/iso/root-image.sh'; root_image_carry release $((1943 * MiB)) $((3229 * MiB)) 100 | grep -q 'stays off the release medium: the ISO would come to about 5236 MiB with it, over 1948 MiB'"
if command -v mkfs.btrfs >/dev/null && command -v btrfs >/dev/null; then
    mkdir -p "$tmp/bt/d"
    head -c 3000000 /dev/zero >"$tmp/bt/d/zeros"
    : >"$tmp/bt.img"
    if mkfs.btrfs -q -f --rootdir "$tmp/bt" --shrink "$tmp/bt.img" >/dev/null 2>&1; then
        used=$(root_image_used "$tmp/bt.img")
        ok "root_image_used reads bytes_used" bash -c '[[ $1 =~ ^[0-9]+$ ]] && (($1 > 0 && $1 < $2))' _ "${used:-x}" "$(stat -c %s "$tmp/bt.img")"
    else
        skip "root_image_used: this mkfs.btrfs has no --rootdir --shrink"
    fi
    no "root_image_used refuses what is no btrfs" root_image_used "$tmp/counts"
else
    skip "root_image_used: no btrfs-progs"
fi

# 6. The wiring.
M=$ROOT/iso/make-image.sh B=$ROOT/iso/build.sh
ok "make-image sources live-root.sh" grep -qx 'source "$HERE/live-root.sh"' "$M"
ok "it decides with no layer first, then with the layer's real size" bash -c 'grep -q "root_image_carry \"\$ISO_COMPRESSION\" \"\$bare\" \"\$size\" \"\$relmargin\"" "$1" && grep -q "root_image_carry \"\$ISO_COMPRESSION\" \"\$((bare + lsize))\" \"\$size\" \"\$relmargin\"" "$1"' _ "$M"
ok "the image and the layer go on together" bash -c 'grep -A6 "^        if ((rc == 0)); then$" "$1" | grep -q "live_layer_swap" && grep -A6 "^        if ((rc == 0)); then$" "$1" | grep -q "root.btrfs"' _ "$M"
ok "sizes are checked as numbers before \$(( )) (ADR 0088's S1a regression)" grep -q '\[\[ $held =~ ^\[0-9\]+\$ && $sfs =~ ^\[0-9\]+\$' "$M"
ok "it prints how much of the image btrfs uses" grep -q 'MiB of it used by btrfs' "$M"
ok "root.tar.zst and shared.list stay (S1d removes them)" bash -c 'grep -q "\$out/root.tar.zst" "$1" && grep -q "\$out/shared.list" "$1"' _ "$M"
ok "build.sh refuses an image without the live root on it, or the other way round" grep -q 'one copy of the root, both or neither' "$B"
ok "build.sh reads the live root as the medium makes it" grep -q 'live() { live_cat "$sfs" "$A" "$from_image" "$1"; }' "$B"
ok "build.sh finds btrfs in the live initramfs" grep -qE '^for mod in squashfs overlay btrfs loop ' "$B"
I2=$ROOT/iso/profile/airootfs/etc/initcpio/install/simurvan-medium
ok "the live initramfs always has btrfs" grep -qx '    add_module "btrfs"' "$I2"
ok "and overlay" grep -qx '    add_module "overlay"' "$I2"
ok "the marker is one path everywhere: live-root.sh" grep -qx 'LIVE_LAYER_MARK=arch/x86_64/airootfs.layer' "$ROOT/iso/live-root.sh"
# ADR 0130: the installer builds the marker from the architecture table;
# the x86_64 row's archiso directory and the pinned unit test keep it this
# same path, byte for byte.
ok "the installer" bash -c 'grep -qF "format!(\"{}/airootfs.layer\", arch.archiso_dir())" "$1" && grep -qF "Self::X86_64 => \"arch/x86_64\"," "$2" && grep -qF "assert_eq!(live_layer(Arch::X86_64), \"arch/x86_64/airootfs.layer\");" "$1"' _ "$ROOT/crates/simurvan-install-core/src/medium.rs" "$ROOT/crates/simurvan-system/src/arch.rs"
ok "the hook" grep -qF 'mark="$base/airootfs.layer"' "$HOOK"
ok "the installer reads the shared files from the live root then" bash -c 'tr -d " \n" <"$1" | grep -qF "f.medium_root().join(crate::medium::live_layer(m.arch)).is_file()"' _ "$ROOT/crates/simurvan-install-core/src/steps.rs"
E=$ROOT/tests/e2e/iso-live.sh
ok "the E2E asserts the live root is the image" grep -q 'PASS the live root is the system image' "$E"
ok "and fails when the medium carries the image but the live root is not on it" grep -q 'FAIL the live root does not stand on the block image' "$E"
ok "and that step 7 took the block path then" grep -q 'PASS step 7 took the block path (ADR 0088) with the image the live root stands on' "$E"
ok "and fails when it copied files then" grep -q 'FAIL step 7 copied files although the live root stands on the block image' "$E"
ok "and measures the medium check" grep -q 'NOTE medium check (ADR 0025)' "$E"
ok "CI runs this test (as root, a root file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/adr_0089_test.sh) == *root* ]]' _ "$ROOT"
# CI's shellcheck lines name files by glob (audit SH-23), so the check asks
# what the lines cover, expanded in the checkout, not how they spell it.
ci_shellchecks() {
    local want=$1 line arg f
    while IFS= read -r line; do
        line=${line#*- run: }
        set -f
        # shellcheck disable=SC2086  # split into the line's words; globs stay unexpanded
        set -- $line
        set +f
        for arg; do
            [[ $arg == -* || $arg == shellcheck || $arg == '&&' || $arg == SCRIPTDIR || $arg == tests || $arg == . ]] && continue
            for f in "$ROOT"/$arg; do [[ $f == "$ROOT/$want" ]] && return 0; done
        done
    done < <(grep -E '^ +(- )?run: shellcheck ' "$ROOT/.github/workflows/ci.yml")
    return 1
}
ok "CI shellchecks live-root.sh" ci_shellchecks iso/live-root.sh
no "and the check sees a file no shellcheck line covers" ci_shellchecks iso/no-such-script.sh

printf '%s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
