#!/usr/bin/env bash
# simurvan:lane root
# ADR 0092 (audit SH-4): the live initramfs's medium search never writes to
# a disk. hooks/simurvan-medium looked for the medium on every partition
# with a plain `mount -r`, fixed disks included and on the first pass:
# ext4 then replays its journal, btrfs its log tree and XFS its log, so a
# Linux left hibernated or shut down uncleanly was written to by a live boot.
#
# 1. The ADR: accepted (2026-12-13), indexed, in the changelog; it cites
#    the kernel's documentation for each option and records what archiso and
#    the third-party distro's ISO do.
# 2. The search (_sm_scan and its handler), run in dash and busybox ash
#    against stand-ins for lsblk, blkid, blockdev, mount and losetup:
#    removable disks from the first pass, the machine's own disks only from
#    the last third of simurvan.medium_wait; every partition made read-only
#    (blockdev --setro) before it is mounted, mounted with its file
#    system's no-replay options and never with a plain `mount -r`, made
#    writable again after (only if it was); a file system with no such
#    options here, or a partition that cannot be made read-only, is never
#    mounted; the medium found stays read-only.
# 3. As root with a loop device: an ext4 copied while mounted (its journal
#    needs recovery) is changed by the old `mount -r` and left byte for byte
#    as it was by the search's own mount, which still reads its files; the
#    same for btrfs and XFS where this kernel has them.
# 4. The wiring: the live initramfs has blockdev, build.sh checks it, CI
#    runs this test as root.
#
# HOOK=path runs 2 and 3 against another copy of the hook (the proof runs
# main's to show they fail there). Writes only to a temporary directory
# (and, for 3, loop devices and mounts it undoes).
# shellcheck disable=SC2016  # $ in the stand-ins' single-quoted scripts is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0092-*.md" 2>/dev/null | sort | head -1)
HOOK=${HOOK:-$ROOT/iso/profile/airootfs/etc/initcpio/hooks/simurvan-medium}
PASS=0 FAIL=0 SKIP=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }
tmp=$(mktemp -d)
loops=() mounts=()
# A loop device let go with losetup -d is only marked to be cleared later,
# and udev is still reading it (losetup(8)); the next one set up may be
# that very device. udevadm settle waits until both are done, so the
# search never mounts a loop device the system is still busy with. Every
# loop device here is set up with attach and let go with detach.
settle() { if command -v udevadm >/dev/null; then udevadm settle; fi; return 0; }
attach() { local l; l=$(losetup -f --show "$1") || return 1; settle; printf '%s\n' "$l"; }
detach() { losetup -d "$1"; settle; }
cleanup() {
    local i
    for ((i = ${#mounts[@]} - 1; i >= 0; i--)); do umount "${mounts[i]}" 2>/dev/null; done
    for i in "${loops[@]}"; do blockdev --setrw "$i" 2>/dev/null; detach "$i" 2>/dev/null; done
    rm -rf -- "$tmp"
}
trap cleanup EXIT

# 1. The ADR.
ok "the ADR exists" test -n "$A"
if [[ -n $A ]]; then
    ok "it is accepted" grep -qxF -- '- Status: accepted (2026-12-13, Saman)' "$A"
    ok "it is audit SH-4" grep -q 'SH-4' "$A"
    ok "it cites the kernel's ext4 documentation (ro,noload)" bash -c "grep -q 'admin-guide/ext4.rst' '$A' && grep -q 'ro,noload' '$A'"
    ok "btrfs's (rescue=nologreplay)" bash -c "grep -q 'rescue=nologreplay' '$A' && grep -qi 'btrfs-man5\|btrfs(5)' '$A'"
    ok "XFS's and f2fs's (norecovery)" bash -c "grep -q 'admin-guide/xfs.rst' '$A' && grep -q 'filesystems/f2fs.rst' '$A'"
    ok "ntfs3's read-only log handling" grep -q 'fs/ntfs3/fslog.c' "$A"
    ok "it records what archiso does" grep -q 'mkinitcpio-archiso' "$A"
    ok "and the third-party distro's ISO" grep -qi "the third-party distro's ISO" "$A"
    ok "it says what was not measured on hardware" grep -qi 'not on real hardware\|no real hardware' "$A"
    ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
    ok "the changelog has it after 0.0.1" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.0\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0092'"
fi

# 2. The search, against stand-ins. Each device is a node under $D (made
# with mknod, so [ -b ] holds; nothing ever opens it: every program that
# would is a stand-in). Its file system, removable flag and what it holds
# are in $S/<name>.{type,rm,holds}; blockdev's read-only flag in
# $S/<name>.ro; every call is logged to $S/calls.
UUID=2026-12-11-00-00-00-00
run_search() { # run_search SHELL WAIT
    "$1" -c '
        S=$1 D=$2 SM_ROOT=$3 HOOK=$4 WAIT=$5 UUID=$6
        archisosearchuuid=$UUID archisosearchfilename=/boot/$UUID.uuid archisodevice=
        log() { printf "%s\n" "$*" >>"$S/calls"; }
        name() { printf "%s" "${1##*/}"; }
        msg() { :; }
        getarg() { [ "$1" = simurvan.medium_wait ] && { echo "$WAIT"; return; }; echo "$2"; }
        sleep() { log "sleep $*"; }
        modprobe() { :; }
        launch_interactive_shell() { log SHELL; }
        lsblk() {
            case "$*" in
                *"RM == 1"*) for f in "$S"/*.rm; do [ "$(cat "$f")" = 1 ] && printf "%s\n" "$D/$(basename "$f" .rm)"; done ;;
                *"RM == 0"*) for f in "$S"/*.rm; do [ "$(cat "$f")" = 0 ] && printf "%s\n" "$D/$(basename "$f" .rm)"; done ;;
                -ndo\ RM\ *) cat "$S/$(name "$3").rm" ;;
                -ndo\ MAJ:MIN\ *) echo "7:99" ;;
                *) : ;;
            esac
        }
        blkid() {
            case "$*" in
                "-o value -s TYPE "*) cat "$S/$(name "$5").type" 2>/dev/null ;;
                "-p -o value -s UUID "*) case "$6" in *.iso) echo "$UUID" ;; esac ;;
                *) return 2 ;;
            esac
        }
        blockdev() {
            log "blockdev $*"
            n=$(name "$2")
            case "$1" in
                --getro) cat "$S/$n.ro" ;;
                --setro) [ -e "$S/$n.cannot-setro" ] && return 1; echo 1 >"$S/$n.ro" ;;
                --setrw) echo 0 >"$S/$n.ro" ;;
            esac
        }
        mountpoint() { [ -e "$S/mounted" ]; }
        mount() {
            log "mount $* (read-only device: $(cat "$S/$(name "$5").ro" 2>/dev/null; true))"
            : >"$S/mounted"
            mkdir -p "$SM_ROOT/run/simurvan/host"
            case "$(cat "$S/$(name "$5").holds" 2>/dev/null)" in
                uuid) mkdir -p "$SM_ROOT/run/simurvan/host/boot" && : >"$SM_ROOT/run/simurvan/host/boot/$UUID.uuid" ;;
                iso) mkdir -p "$SM_ROOT/run/simurvan/host/isos" && : >"$SM_ROOT/run/simurvan/host/isos/simurvan.iso" ;;
            esac
        }
        umount() { log "umount $*"; rm -f "$S/mounted"; rm -rf "$SM_ROOT/run/simurvan/host"/*; }
        losetup() { log "losetup $*"; echo /dev/loop9; }
        . "$HOOK"
        _sm_log() { log "LOG $*"; }
        simurvan_live_mount_handler() { log "LIVE $archisodevice"; }
        simurvan_medium_mount_handler /new_root
        :' _ "$S" "$D" "$tmp/root" "$HOOK" "$2" "$UUID"
}
dev() { # dev NAME TYPE RM [HOLDS] [ro]
    mknod "$D/$1" b 7 $((200 + $(find "$S" -name '*.rm' | wc -l))) 2>/dev/null || return 1
    printf '%s\n' "$2" >"$S/$1.type"
    printf '%s\n' "$3" >"$S/$1.rm"
    printf '%s\n' "${4:-}" >"$S/$1.holds"
    printf '%s\n' "$([[ ${5:-} == ro ]] && echo 1 || echo 0)" >"$S/$1.ro"
}
fresh() {
    rm -rf -- "$tmp/s" "$tmp/d" "$tmp/root"
    S=$tmp/s D=$tmp/d
    mkdir -p "$S" "$D" "$tmp/root"
}
calls() { cat "$S/calls" 2>/dev/null; }
# blockdev --setro DEV, then its mount, then blockdev --setrw DEV, in order
setro_mount_setrw() {
    awk -v d="$1" '$0 == "blockdev --setro " d && !s {s=NR}
        index($0, "mount -t ") == 1 && index($0, " " d " ") && s && !m {m=NR}
        $0 == "blockdev --setrw " d && m && !w {w=NR}
        END {exit !(s && m && w && s < m && m < w)}' "$S/calls"
}
# the 1-based pass a line of the calls falls in (passes are split by sleep)
pass_of() { awk -v pat="$1" 'index($0, pat) { print n + 1; exit } /^sleep / { n++ }' "$S/calls"; }
shells=(dash)
command -v busybox >/dev/null && shells+=("busybox ash")
if ((EUID != 0)); then
    skip "the search against stand-ins: not root (its devices are made with mknod)"
    shells=()
fi
for sh in "${shells[@]}"; do
    read -r -a shc <<<"$sh"
    if ! command -v "${shc[0]}" >/dev/null; then
        skip "the search in $sh: not installed"
        continue
    fi
    if [[ ${#shc[@]} -gt 1 ]]; then
        printf '#!/bin/sh\nexec %s "$@"\n' "$sh" >"$tmp/shwrap"
        chmod +x "$tmp/shwrap"
        run=$tmp/shwrap
    else
        run=${shc[0]}
    fi
    # A: nothing is the medium. A stick, and the machine's own disks with
    # every kind of file system.
    fresh
    dev stick1 exfat 1
    dev nvme0n1p1 vfat 0
    dev nvme0n1p2 ext4 0
    dev nvme0n1p3 btrfs 0
    dev nvme0n1p4 xfs 0
    dev nvme0n1p5 f2fs 0
    dev nvme0n1p6 ntfs 0
    dev nvme0n1p7 ext3 0
    dev nvme0n1p8 swap 0
    dev nvme0n1p9 crypto_LUKS 0
    dev sdc1 ext4 0 '' ro
    dev sdd1 ext4 0
    : >"$S/sdd1.cannot-setro"
    run_search "$run" 45 >/dev/null 2>&1
    c=$(calls)
    ok "[$sh] with nothing found the search gives up into the rescue shell" grep -qx SHELL <<<"$c"
    ok "[$sh] after 23 passes for 45 s (as before)" test "$(grep -c '^sleep ' <<<"$c")" = 22
    ok "[$sh] the stick is looked into from the first pass" test "$(pass_of "$D/stick1 ")" = 1
    ok "[$sh] the machine's own disks only from pass 16, the last third" test "$(pass_of "$D/nvme0n1p2 ")" = 16
    no "[$sh] never before" bash -c 'awk "/^sleep /{n++} n<15 && /nvme0n1/" "$1" | grep -q .' _ "$S/calls"
    ok "[$sh] the log says from which pass" grep -q 'fixed disks from pass 16' <<<"$c"
    no "[$sh] no plain mount -r" grep -q '^mount -r' <<<"$c"
    ok "[$sh] ext4 is mounted ro,noload, its device read-only" grep -qF "mount -t ext4 -o ro,noload $D/nvme0n1p2 $tmp/root/run/simurvan/host (read-only device: 1)" <<<"$c"
    ok "[$sh] ext3 too" grep -qF "mount -t ext3 -o ro,noload $D/nvme0n1p7 " <<<"$c"
    ok "[$sh] btrfs ro,rescue=nologreplay" grep -qF "mount -t btrfs -o ro,rescue=nologreplay $D/nvme0n1p3 " <<<"$c"
    ok "[$sh] xfs ro,norecovery" grep -qF "mount -t xfs -o ro,norecovery $D/nvme0n1p4 " <<<"$c"
    ok "[$sh] f2fs ro,norecovery" grep -qF "mount -t f2fs -o ro,norecovery $D/nvme0n1p5 " <<<"$c"
    ok "[$sh] ntfs, vfat and exfat ro" bash -c 'grep -qF "mount -t ntfs -o ro $2/nvme0n1p6 " <<<"$1" && grep -qF "mount -t vfat -o ro $2/nvme0n1p1 " <<<"$1" && grep -qF "mount -t exfat -o ro $2/stick1 " <<<"$1"' _ "$c" "$D"
    no "[$sh] every mount on a read-only device" grep -q '^mount .*(read-only device: 0)' <<<"$c"
    no "[$sh] swap and LUKS are never mounted" grep -qE "^mount .*$D/nvme0n1p[89] " <<<"$c"
    no "[$sh] a partition that cannot be made read-only is never mounted" grep -q "^mount .*$D/sdd1 " <<<"$c"
    ok "[$sh] each partition looked into is writable again after" bash -c 'for n in stick1 nvme0n1p1 nvme0n1p2 nvme0n1p3 nvme0n1p4 nvme0n1p5 nvme0n1p6 nvme0n1p7; do [ "$(cat "$1/$n.ro")" = 0 ] || exit 1; done' _ "$S"
    ok "[$sh] made read-only before, writable after, each time" setro_mount_setrw "$D/nvme0n1p2"
    ok "[$sh] one that was read-only already stays so" test "$(cat "$S/sdc1.ro")" = 1
    no "[$sh] and is never made writable" grep -qF "blockdev --setrw $D/sdc1" <<<"$c"
    # B: the ISO as a file on a stick (Ventoy, YUMI): found on pass 1; the
    # stick's partition stays mounted, read-only, and the file is a loop.
    fresh
    dev nvme0n1p2 ext4 0
    dev stick1 exfat 1 iso
    run_search "$run" 45 >/dev/null 2>&1
    c=$(calls)
    ok "[$sh] the ISO file on a stick is found on the first pass" grep -qx "LIVE /dev/loop9" <<<"$c"
    no "[$sh] without a look at the machine's own disks" grep -q nvme0n1p2 <<<"$c"
    ok "[$sh] attached read-only" grep -qF "losetup -r -f --show $tmp/root/run/simurvan/host/isos/simurvan.iso" <<<"$c"
    ok "[$sh] its partition stays read-only" test "$(cat "$S/stick1.ro")" = 1
    no "[$sh] and mounted" grep -q '^umount' <<<"$c"
    # C: a file copy (/boot/<UUID>.uuid) on the machine's own ext4, found
    # in the last third; it stays read-only for archiso to mount.
    fresh
    dev stick1 vfat 1
    dev nvme0n1p2 ext4 0 uuid
    run_search "$run" 45 >/dev/null 2>&1
    c=$(calls)
    ok "[$sh] a copy on an internal ext4 is found at pass 16" test "$(pass_of "LIVE $D/nvme0n1p2")" = 16
    ok "[$sh] it is mounted ro,noload to be looked into" grep -qF "mount -t ext4 -o ro,noload $D/nvme0n1p2 " <<<"$c"
    ok "[$sh] and is left read-only for archiso" test "$(cat "$S/nvme0n1p2.ro")" = 1
    # D: simurvan.medium_wait=0, one pass: the machine's disks in it.
    fresh
    dev nvme0n1p2 ext4 0
    run_search "$run" 0 >/dev/null 2>&1
    c=$(calls)
    ok "[$sh] with medium_wait=0 the one pass looks at every disk" grep -qF "mount -t ext4 -o ro,noload $D/nvme0n1p2 " <<<"$c"
    no "[$sh] and does not wait" grep -q '^sleep' <<<"$c"
done
ok "the hook parses in dash" dash -n "$HOOK"

# 3. A real file system whose journal needs recovery, on a loop device.
sumof() { sha256sum "$1" | cut -d' ' -f1; }
# dirty FS IMG: a file system of FS in IMG holding hello.txt, copied while
# mounted (so its journal or log still needs replaying).
dirty() {
    local fs=$1 img=$2 l m=$tmp/mk
    rm -f "$img" "$img.live"
    truncate -s 320M "$img.live"
    case $fs in
        ext4) mkfs.ext4 -q -F "$img.live" ;;
        btrfs) mkfs.btrfs -q -f "$img.live" ;;
        xfs) mkfs.xfs -q -f "$img.live" ;;
    esac >/dev/null 2>&1 || return 1
    l=$(attach "$img.live") || return 1
    mkdir -p "$m"
    if ! mount -t "$fs" -o "$([[ $fs == ext4 ]] && echo commit=60 || echo defaults)" "$l" "$m" 2>/dev/null; then
        detach "$l"
        return 1
    fi
    # hello.txt in place (a freeze writes everything home); late.txt only
    # fsync'd since: in the journal (ext4), the log tree (btrfs) or the log
    # (XFS), not yet in place.
    printf 'hello\n' >"$m/hello.txt"
    sync
    fsfreeze -f "$m" 2>/dev/null && fsfreeze -u "$m"
    printf 'late\n' >"$m/late.txt"
    python3 -c 'import os,sys; f=os.open(sys.argv[1], os.O_RDWR); os.fsync(f)' "$m/late.txt"
    cp --sparse=always "$img.live" "$img"
    umount "$m"
    detach "$l"
    rm -f "$img.live"
}
# the search's own mount of IMG's file system as FS, sourced from the hook
search_mount() { # search_mount SHELL LOOP FS: prints the file read
    "$1" -c '
        msg() { :; }
        . "$1"
        _sm_host=$4
        mkdir -p "$_sm_host"
        _sm_mount "$2" "$3" || { echo "NOT MOUNTED"; exit 1; }
        cat "$_sm_host/hello.txt"
        [ -e "$_sm_host/late.txt" ] || echo "late.txt: not seen (left in the journal)"
        _sm_release "$2"
        echo "rw after: $(blockdev --getro "$2")"' _ "$HOOK" "$2" "$3" "$tmp/host"
}
if ((EUID != 0)) || ! command -v losetup >/dev/null; then
    skip "real file systems: not root"
else
    for fs in ext4 btrfs xfs; do
        img=$tmp/$fs.img
        if ! grep -qw "$fs" /proc/filesystems && ! modprobe -q "$fs" 2>/dev/null; then
            skip "$fs: this kernel has no $fs"
            continue
        fi
        if ! command -v "mkfs.$fs" >/dev/null || ! dirty "$fs" "$img"; then
            skip "$fs: cannot make a dirty $fs here"
            continue
        fi
        if [[ $fs == ext4 ]]; then
            ok "ext4: the copy's journal needs recovery" bash -c 'dumpe2fs -h "$1" 2>/dev/null | grep -q "^Filesystem features:.*needs_recovery"' _ "$img"
        fi
        cp --sparse=always "$img" "$img.old"
        # Before: archiso's and the old search's plain mount -r.
        before=$(sumof "$img.old")
        l=$(attach "$img.old") && loops+=("$l")
        mkdir -p "$tmp/old"
        if mount -r "$l" "$tmp/old" 2>/dev/null; then
            umount "$tmp/old"
            if [[ $(sumof "$img.old") != "$before" ]]; then
                printf 'NOTE %s: a plain mount -r changed it (%s -> %s)\n' "$fs" "$before" "$(sumof "$img.old")"
            else
                printf 'NOTE %s: a plain mount -r left this copy as it was (nothing pending to replay)\n' "$fs"
            fi
        fi
        detach "$l"
        [[ $fs == ext4 ]] && ok "ext4: a plain mount -r writes to it (the bug)" test "$(sumof "$img.old")" != "$before"
        # After: the search's own mount, in each shell.
        for sh in dash busybox; do
            command -v "$sh" >/dev/null || continue
            cp --sparse=always "$img" "$img.$sh"
            before=$(sumof "$img.$sh")
            l=$(attach "$img.$sh") && loops+=("$l")
            if [[ $sh == busybox ]]; then
                printf '#!/bin/sh\nexec busybox ash "$@"\n' >"$tmp/bbwrap"
                chmod +x "$tmp/bbwrap"
                out=$(search_mount "$tmp/bbwrap" "$l" "$fs" 2>&1)
            else
                out=$(search_mount dash "$l" "$fs" 2>&1)
            fi
            ok "$fs [$sh]: the search's mount reads its files" grep -qx hello <<<"$out"
            # When it does not, say what the search and the kernel said.
            grep -qx hello <<<"$out" || printf 'NOTE %s [%s]: the search said: %s; the kernel: %s\n' "$fs" "$sh" "$(tr '\n' ' ' <<<"$out")" "$(dmesg 2>/dev/null | tail -n 3 | tr '\n' ' ')"
            grep -q '^late.txt' <<<"$out" && printf 'NOTE %s [%s]: %s\n' "$fs" "$sh" "$(grep '^late.txt' <<<"$out")"
            ok "$fs [$sh]: the device is writable again after" grep -qx 'rw after: 0' <<<"$out"
            detach "$l"
            ok "$fs [$sh]: not one byte of it changed" test "$(sumof "$img.$sh")" = "$before"
            printf 'NOTE %s [%s]: sha256 %s before and %s after the search mounted it\n' "$fs" "$sh" "$before" "$(sumof "$img.$sh")"
        done
    done
fi

# 4. The wiring.
I=$ROOT/iso/profile/airootfs/etc/initcpio/install/simurvan-medium
ok "the live initramfs has blockdev" grep -qx '    add_binary blockdev' "$I"
ok "build.sh checks it is there" grep -qE '^for c in .* blockdev .*; do$' "$ROOT/iso/build.sh"
no "the hook mounts nothing with a plain mount -r" grep -nE '^[^#]*(^|[[:space:]])mount -r ' "$HOOK"
ok "every loop device here is set up and let go through attach and detach, which settle udev" test "$(grep -cE '^[^#]*losetup -(f|d) ' "${BASH_SOURCE[0]}")" = 2
ok "CI runs this test as root (a root file of tests/run)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/adr_0092_test.sh) == *root* ]]' _ "$ROOT"

printf '%s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
