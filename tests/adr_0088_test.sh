#!/usr/bin/env bash
# simurvan:lane root arch
# ADR 0088 (S1b of ADR 0086): step 7 writes the block image to the disk as
# it is, makes it the machine's own and grows it to the partition; the ISO
# carries the image only where it fits; the ADR claims no install time.
#
# 1. The ADR: what it decides, no install time claimed, indexed.
# 2. iso/root-image.sh root_image_carry: the fast ISO's 2900 MiB limit.
# 3. iso/make-image.sh keeps the built root until the block image took it,
#    and measures it outside $(( )) (the S1a regression).
# 4. With btrfs-progs (mkfs.btrfs, btrfstune, btrfs) and the installer: a
#    small block image made as the ISO makes it (label, subvolumes,
#    --shrink), written to a file by `simurvan-installer
#    --block-image-write` (the install's own planner, check and writer),
#    refused when changed; btrfstune as `--block-image-after` says: a new
#    UUID, the image's kept as metadata_uuid, still a whole btrfs.
# 5. As root with loop devices: the same onto a loop device bigger than the
#    image, the subvolumes mounted, `btrfs filesystem resize max`: the file
#    system grows to the device, its UUID is the new one in the kernel's
#    eyes too. Skipped (said, not failed) where the environment has no
#    loop device or is not root, as in an unprivileged container.
# 6. As root with a loop device: a device in use (a file system mounted
#    from it) is refused as busy, and nothing is written to it (audit
#    RX-IN-6). Skipped the same way, or without mkfs.ext2.
#
# INSTALLER is the simurvan-installer binary (default target/debug).
# Writes only to a temporary directory (and, for 5, one loop device it
# detaches).
# shellcheck disable=SC2016  # $ in grep patterns and inner bash -c is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER=${INSTALLER:-$ROOT/target/debug/simurvan-installer}
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0088-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0 SKIP=0
ok() { local n=$1; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; fi; }
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }

# 1. The ADR.
ok "the ADR exists" test -n "$A"
[[ -n $A ]] || { printf '%s passed, %s failed\n' "$PASS" "$((FAIL + 1))"; exit 1; }
ok "it is proposed" grep -q '^- Status: proposed' "$A"
ok "it is S1b of ADR 0086 and builds on 0087" grep -q 'S1b of \[0086\]' "$A"
ok "it names the baseline run" grep -q "48676311969" "$A"
ok "it says VM, not hardware" grep -q "not real hardware" "$A"
ok "it calls the saving an estimate" grep -q "an estimate until" "$A"
ok "it decides btrfstune -M against -U" grep -q 'btrfstune -M' "$A"
ok "it answers ADR 0087's open question 4" grep -q 'ADR 0087 decision 4' "$A"
ok "it names the fallback" grep -qi 'fallback' "$A"
ok "it names the fast ISO's 2900 MiB" grep -q '2900 MiB' "$A"
no "it claims no measured install time of its own" grep -qE 'installs? in [0-9.]+ ?s\b' "$A"
ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
ok "the changelog has it after 0.0.1" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.0\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0088'"
ok "ADR 0087 is not edited in place: still proposed, S1a still 'not on the medium'" \
    bash -c "grep -q '^- Status: proposed (2026-12-11)' '$ROOT/docs/adr/0087-the-new-system-is-one-block-image.md' && grep -q 'the same twice; not on the medium' '$ROOT/docs/adr/0087-the-new-system-is-one-block-image.md'"

# 2. Whether the medium carries it.
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
MiB=$((1 << 20))
carry() { root_image_carry "$@" >/dev/null 2>&1; }
ok "fast: 2000 + 800 MiB (+64 margin) is carried" carry fast $((2000 * MiB)) $((800 * MiB))
no "fast: 2000 + 836 MiB (+64 margin = 2900) is not" carry fast $((2000 * MiB)) $((836 * MiB))
no "fast: 2126 + 1600 MiB is not" carry fast $((2126 * MiB)) $((1600 * MiB))
ok "a smaller margin lets it on" env ROOT_IMAGE_MARGIN_MIB=0 bash -c "source '$ROOT/iso/root-image.sh'; root_image_carry fast $((2000 * MiB)) $((899 * MiB))"
no "release: never before S1c" carry release 1 1
rc=0; root_image_carry fast x 1 >/dev/null 2>&1 || rc=$?
ok "a size that is no number is a wrong call (2)" test "$rc" = 2
rc=0; root_image_carry small 1 1 >/dev/null 2>&1 || rc=$?
ok "an unknown profile is a wrong call (2)" test "$rc" = 2
ok "the verdict names the limit and the sizes" bash -c "source '$ROOT/iso/root-image.sh'; root_image_carry fast $((2126 * MiB)) $((1600 * MiB)) | grep -q 'stays off the medium: the fast ISO would come to about 3790 MiB with it, over its 2900 MiB limit'"
ok "the installer's constant is the same limit" grep -q 'pub const FAST_LIMIT_MIB: u64 = 2900;' "$ROOT/crates/simurvan-install-core/src/block_image.rs"
ok "build.sh's fast limit is the same" grep -q '2900 << 20' "$ROOT/iso/compression.sh"

# 3. make-image.sh: the root stays until the block image took it.
M=$ROOT/iso/make-image.sh
built_at=$(grep -n '^pacstrap .*"\$tgt"' "$M" | head -n1 | cut -d: -f1)
stage_at=$(grep -n 'root_image_stage "\$tgt"' "$M" | head -n1 | cut -d: -f1)
removed=$(awk -v a="${built_at:-0}" -v b="${stage_at:-0}" 'NR > a && NR < b && /rm -rf -- .*"\$tgt"/' "$M")
ok "make-image builds the root, then stages it" test "${built_at:-0}" -gt 0 -a "${stage_at:-0}" -gt "${built_at:-0}"
ok "nothing removes the built root between pacstrap and root_image_stage" test -z "$removed"
no "no du inside \$(( )) (an arithmetic error ends the block without set -e)" grep -qE '\$\(\(\$\(du' "$M"
ok "make-image puts it on the medium only through root_image_carry" grep -q 'verdict=$(root_image_carry "$ISO_COMPRESSION"' "$M"
ok "and as simurvan/image/root.btrfs, checked again" bash -c "grep -q 'install -m644 -- \"\$blk\" \"\$out/root.btrfs\"' '$M' && grep -q 'the block image on the medium is not the one checked' '$M'"
ok "build.sh gives it the ESP image's size" grep -q 'SIMURVAN_ISO_EXTRA_BYTES=$efi_bytes' "$ROOT/iso/build.sh"
ok "the installer's name for it is the same" grep -q 'pub const BLOCK: &str = "root.btrfs";' "$ROOT/crates/simurvan-install-core/src/block_image.rs"

# 4. A real btrfs, written and tuned by the installer's own steps.
have=1
for t in mkfs.btrfs btrfstune btrfs sha256sum; do
    command -v "$t" >/dev/null || { have=0; skip "btrfs part: no $t (install btrfs-progs)"; break; }
done
if ((have)) && [[ ! -x $INSTALLER ]]; then
    have=0
    printf 'FAIL no %s (cargo build -p simurvan-installer)\n' "$INSTALLER"
    FAIL=$((FAIL + 1))
fi
tmp=$(mktemp -d)
loop=
cleanup() {
    [[ -n $loop ]] && { umount -R "$tmp/mnt" "$tmp/held" 2>/dev/null; losetup -d "$loop" 2>/dev/null; }
    rm -rf -- "$tmp"
}
trap cleanup EXIT
super() { btrfs inspect-internal dump-super -- "$1" 2>/dev/null | awk -v k="$2" '$1 == k {print $2}'; }
if ((have)); then
    tree=$tmp/stage
    mkdir -p "$tree/@/etc" "$tree/@/home" "$tree/@/.snapshots" "$tree/@/var/log" "$tree/@/var/cache/pacman/pkg" "$tree/@/boot" \
        "$tree/@home" "$tree/@snapshots" "$tree/@log" "$tree/@pkg"
    printf 'simurvan\n' >"$tree/@/etc/hostname"
    for ((i = 0; i < 2000; i++)); do printf 'line %d of a file that compresses\n' "$i"; done >"$tree/@/etc/big"
    img=$tmp/root.btrfs
    : >"$img"
    sv=()
    for s in @ @home @snapshots @log @pkg; do sv+=(--subvol "rw:$s"); done
    ok "mkfs.btrfs writes a block image as the ISO does" \
        mkfs.btrfs -f -q --label simurvan --rootdir "$tree" --compress zstd:3 --shrink "${sv[@]}" "$img"
    size=$(stat -c %s -- "$img")
    sum=$(sha256sum <"$img" | cut -d' ' -f1)
    old=$(super "$img" fsid)
    ok "the image is labelled simurvan" test "$(super "$img" label)" = simurvan
    ok "and whole sectors" test $((size % 4096)) = 0

    dev=$tmp/disk
    truncate -s $((size + 64 * MiB)) "$dev"
    ok "--block-image-write writes it" "$INSTALLER" --block-image-write "$img" "$sum" "$dev"
    ok "the device starts with the image, byte for byte" \
        test "$(head -c "$size" -- "$dev" | sha256sum | cut -d' ' -f1)" = "$sum"
    ok "the device keeps its size" test "$(stat -c %s -- "$dev")" = $((size + 64 * MiB))

    bad=$tmp/changed.btrfs
    cp -- "$img" "$bad"
    printf '\x01' | dd of="$bad" bs=1 seek=$((size - 4096)) conv=notrunc status=none
    clean=$tmp/clean
    truncate -s $((size + 64 * MiB)) "$clean"
    no "a changed image is refused" "$INSTALLER" --block-image-write "$bad" "$sum" "$clean"
    ok "and nothing of it is written" test "$(sha256sum <"$clean" | cut -d' ' -f1)" = "$(head -c $((size + 64 * MiB)) /dev/zero | sha256sum | cut -d' ' -f1)"
    small=$tmp/small
    truncate -s $((size - 4096)) "$small"
    no "an image larger than the partition is refused" "$INSTALLER" --block-image-write "$img" "$sum" "$small"
    no "a wrong SHA-256 is refused" "$INSTALLER" --block-image-write "$img" "$(printf '0%.0s' {1..64})" "$clean"

    new=$(cat /proc/sys/kernel/random/uuid)
    mapfile -t after < <("$INSTALLER" --block-image-after "$dev" "$tmp/mnt" "$new")
    ok "--block-image-after: btrfstune -M NEW before the mount" test "${after[0]:-}" = "before btrfstune -M $new $dev"
    ok "--block-image-after: resize max after it" test "${after[1]:-}" = "after btrfs filesystem resize max $tmp/mnt"
    ok "no -U or -u (every metadata block rewritten)" bash -c '! grep -qE " -[uU]( |$)" <<<"$1"' _ "${after[*]}"
    read -r -a cmd <<<"${after[0]#before }"
    ok "btrfstune -M runs on the copy" "${cmd[@]}"
    ok "the copy has the new UUID" test "$(super "$dev" fsid)" = "$new"
    ok "the image's UUID stays in its metadata" test "$(super "$dev" metadata_uuid)" = "$old"
    ok "the image itself is untouched" test "$(sha256sum <"$img" | cut -d' ' -f1)" = "$sum"
    ok "the copy is a whole btrfs" btrfs check --readonly -- "$dev"

    # 5. On a loop device: mounted and grown.
    if ((EUID != 0)); then
        skip "loop part: not root"
    # The kernel refuses to resize a btrfs to under 256 MiB (EINVAL in
    # btrfs_ioctl_resize), so the loop device is grown past that first: a
    # real root partition is always far larger. Sparse, so it costs nothing.
    elif ! truncate -s $((size + 320 * MiB)) -- "$dev" ||
        ! command -v losetup >/dev/null || ! loop=$(losetup --find --show -- "$dev" 2>/dev/null); then
        loop=
        skip "loop part: no loop device here (an unprivileged container)"
    else
        mkdir -p "$tmp/mnt"
        if mount -t btrfs -o subvol=@,compress=zstd:1,noatime "$loop" "$tmp/mnt" 2>/dev/null; then
            ok "the subvolume @ mounts by name" test "$(findmnt -no FSROOT "$tmp/mnt")" = /@
            ok "with its files" test "$(cat "$tmp/mnt/etc/hostname")" = simurvan
            ok "the kernel sees the new UUID" test "$(findmnt -no UUID "$tmp/mnt")" = "$new"
            ok "@home mounts too" mount -t btrfs -o subvol=@home "$loop" "$tmp/mnt/home"
            before=$(btrfs filesystem show --raw "$tmp/mnt" | awk '$1 == "devid" {print $4}')
            read -r -a cmd <<<"${after[1]#after }"
            ok "btrfs filesystem resize max runs" "${cmd[@]}"
            grown=$(btrfs filesystem show --raw "$tmp/mnt" | awk '$1 == "devid" {print $4}')
            devsize=$(blockdev --getsize64 "$loop")
            ok "it grew ($before to $grown bytes)" test "${grown:-0}" -gt "${before:-0}"
            ok "to the whole device (within a sector)" test $((devsize - ${grown:-0})) -lt 4096
            ok "a file written after the resize is read back" bash -c 'head -c 33554432 /dev/urandom >"$1/var-after" && sync && test "$(stat -c %s "$1/var-after")" = 33554432' _ "$tmp/mnt"
            umount -R "$tmp/mnt"
            ok "still a whole btrfs after the resize" btrfs check --readonly -- "$loop"
            ok "and its superblock says the device's size" test "$(super "$loop" dev_item.total_bytes)" = "$grown"
        else
            skip "loop part: btrfs does not mount here (no btrfs module)"
        fi
        losetup -d "$loop"
        loop=
    fi

    # 6. A device in use is not written to.
    if ((EUID != 0)); then
        skip "in-use part: not root"
    elif ! command -v mkfs.ext2 >/dev/null; then
        skip "in-use part: no mkfs.ext2 (install e2fsprogs)"
    else
        busy=$tmp/busy
        truncate -s $((size + 64 * MiB)) -- "$busy"
        if ! mkfs.ext2 -q -F -- "$busy" >/dev/null 2>&1 || ! loop=$(losetup --find --show -- "$busy" 2>/dev/null); then
            loop=
            skip "in-use part: no loop device here (an unprivileged container)"
        else
            mkdir -p "$tmp/held"
            if mount -t ext2 -- "$loop" "$tmp/held" 2>/dev/null; then
                first() { head -c "$MiB" -- "$loop" | sha256sum | cut -d' ' -f1; }
                held=$(first)
                out=$("$INSTALLER" --block-image-write "$img" "$sum" "$loop" 2>&1)
                rc=$?
                ok "a device with a file system mounted from it is refused" test "$rc" -ne 0
                ok "as busy (opened with O_EXCL)" grep -q 'Device or resource busy' <<<"$out"
                ok "and nothing of it is written" test "$(first)" = "$held"
                umount -- "$tmp/held"
            else
                skip "in-use part: ext2 does not mount here"
            fi
            losetup -d "$loop"
            loop=
        fi
    fi
fi

printf '%s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
