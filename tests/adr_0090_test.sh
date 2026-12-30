#!/usr/bin/env bash
# simurvan:lane root arch
# ADR 0090 (S1e of ADR 0086): the block image is written single, its data
# compressed (zstd 6 fast, 15 release), measured on every build and
# guarded; step 7 makes the installed metadata DUP again.
#
# 1. The ADR: what it decides, the measured figures it rests on, no install
#    time claimed; indexed, in the changelog and docs/ISO.md; the merged
#    ADRs 0087 to 0089 not edited.
# 2. The installer's mkfs.btrfs call (--root-image-mkfs): single metadata
#    and data, zstd 6 fast and 15 release, nothing DUP; the commands after
#    step 7's write (--block-image-after): the balance to DUP after the
#    resize, metadata only.
# 3. root_image_guard on numbers: today's CI image refused (DUP chunks,
#    empty chunks), good figures passed, each limit, wrong input refused
#    (2), never an arithmetic error.
# 4. With btrfs-progs 7.3 or later (CI's Arch job): an image built through
#    iso/root-image.sh with the real flags is whole, the same twice, single
#    throughout, its data really compressed (zstd extents in @, btrfs using
#    a fraction of the files' size), release no larger than fast; the guard
#    passes it and refuses a DUP image and an uncompressed one. Skipped,
#    and said, with an older btrfs-progs.
# 5. As root with a loop device and btrfs (CI's Rust job): a single image
#    written by the installer, tuned, mounted, grown and balanced as step 7
#    does: metadata and system DUP after, data single, the files there, the
#    file system whole. Skipped, and said, without them.
# 6. The wiring: make-image.sh measures and guards every image, outside any
#    unchecked $(( )), and prints the medium with and without the archives;
#    CI runs this test in both jobs.
#
# INSTALLER is the simurvan-installer binary (default target/debug).
# Writes only to a temporary directory (and, for 5, a loop device it
# detaches and a mount it undoes).
# shellcheck disable=SC2016  # $ in grep patterns and inner bash -c is literal
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALLER=${INSTALLER:-$ROOT/target/debug/simurvan-installer}
A=$(find "$ROOT/docs/adr" -maxdepth 1 -name "0090-*.md" 2>/dev/null | sort | head -1)
PASS=0 FAIL=0 SKIP=0
# A failed ok keeps the command's own output: a loop-mount step that failed
# once on a CI runner left only its name, which said nothing about why.
ok() {
    local n=$1 out
    shift
    if out=$("$@" 2>&1); then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL %s\n' "$n"
        [[ -z $out ]] || printf '%s\n' "$out" | sed 's/^/     | /' | head -n 20
    fi
}
no() { local n=$1; shift; if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$n"; else PASS=$((PASS + 1)); fi; }
rc_is() { local n=$1 want=$2 got; shift 2; "$@" >/dev/null 2>&1; got=$?; if [[ $got == "$want" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s (exit %s, not %s)\n' "$n" "$got" "$want"; fi; }
skip() { SKIP=$((SKIP + 1)); printf 'SKIP %s\n' "$*"; }
MiB=$((1 << 20))
tmp=$(mktemp -d)
loop=
cleanup() {
    if [[ -n $loop ]]; then
        umount -R "$tmp/mnt" 2>/dev/null
        losetup -d "$loop" 2>/dev/null
    fi
    rm -rf -- "$tmp"
}
trap cleanup EXIT

# 1. The ADR.
ok "the ADR exists" test -n "$A"
[[ -n $A ]] || { printf '%s passed, %s failed\n' "$PASS" "$((FAIL + 1))"; exit 1; }
ok "it is proposed" grep -q '^- Status: proposed' "$A"
ok "it is S1e of ADR 0086 and builds on 0087, 0088 and 0089" bash -c "grep -q 'S1e of \[0086\]' '$A' && grep -q '\[0087\]' '$A' && grep -q '\[0088\]' '$A' && grep -q '\[0089\]' '$A'"
ok "it names the run whose sizes it rests on" grep -q '48767192245' "$A"
ok "it gives the measured image, its use and its files" bash -c "grep -q '3229' '$A' && grep -q '2006' '$A' && grep -q '3732' '$A'"
ok "it names the three causes in btrfs-progs" bash -c "grep -q 'btrfs_try_chunk_alloc' '$A' && grep -q 'init_alloc_chunk_ctl_policy_regular' '$A' && grep -q 'btrfs_mkfs_shrink_fs' '$A'"
ok "it decides single, DUP again in step 7, zstd 6 fast" bash -c "grep -q -- '--metadata single --data single' '$A' && grep -q -- '-mconvert=dup,soft' '$A' && grep -q 'is 6' '$A'"
ok "it says neither ISO carries the image yet" grep -q 'still neither ISO carries it' "$A"
ok "it reports with and without root.tar.zst" grep -q 'without `root.tar.zst`' "$A"
no "it claims no measured install time of its own" grep -qE 'installs? in [0-9.]+ ?s\b' "$A"
ok "the index lists it" grep -q "$(basename "$A")" "$ROOT/docs/adr/README.md"
ok "the changelog has it after 0.0.1" bash -c "sed -n '/^## \[Unreleased\]/,/^## \[0\.0\.1\]/p' '$ROOT/CHANGELOG.md' | grep -q 'ADR 0090'"
ok "docs/ISO.md says how the image is written" grep -q 'ADR 0090' "$ROOT/docs/ISO.md"
ok "ADR 0087 is not edited in place" bash -c "grep -q 'the same twice; not on the medium' '$ROOT/docs/adr/0087-the-new-system-is-one-block-image.md' && ! grep -q 'ADR 0090\|0090' '$ROOT/docs/adr/0087-the-new-system-is-one-block-image.md'"
ok "ADR 0088 is not edited in place" bash -c "grep -q 'A release ISO does not carry it' '$ROOT/docs/adr/0088-step-7-writes-the-block-image.md' && ! grep -q '0090' '$ROOT/docs/adr/0088-step-7-writes-the-block-image.md'"
ok "ADR 0089 is not edited in place" bash -c "grep -q 'neither ISO carries it' '$ROOT/docs/adr/0089-the-live-system-boots-from-the-system-image.md' && ! grep -q '0090' '$ROOT/docs/adr/0089-the-live-system-boots-from-the-system-image.md'"

# 2. The installer's calls.
have_installer=0
if [[ -x $INSTALLER ]]; then
    have_installer=1
    st=$tmp/calls
    mkdir -p "$st/@/var/lib/pacman/local/a-1-1"
    printf '%%NAME%%\na\n\n%%BUILDDATE%%\n1765000000\n' >"$st/@/var/lib/pacman/local/a-1-1/desc"
    fast=$("$INSTALLER" --root-image-mkfs "$st" /w/root.btrfs fast)
    release=$("$INSTALLER" --root-image-mkfs "$st" /w/root.btrfs release)
    args() { sed -n 's/^arg //p' <<<"$1" | tr '\n' ' '; }
    ok "fast: metadata and data single" grep -qF -- '--metadata single --data single --compress zstd:6 --shrink' <<<"$(args "$fast")"
    ok "release: metadata and data single, zstd 15" grep -qF -- '--metadata single --data single --compress zstd:15 --shrink' <<<"$(args "$release")"
    no "nothing is DUP in the image" grep -qi 'dup' <<<"$fast$release"
    ok "the UUIDs are still derived (0087)" bash -c 'grep -qx "arg --uuid" <<<"$1" && grep -qx "arg --device-uuid" <<<"$1" && grep -q "^env DETERMINISTIC_SEED=1$" <<<"$1"' _ "$fast"
    mapfile -t after < <("$INSTALLER" --block-image-after /dev/vda2 /mnt 01234567-89ab-4cde-8f01-23456789abcd)
    ok "after the write: btrfstune -M first" test "${after[0]:-}" = "before btrfstune -M 01234567-89ab-4cde-8f01-23456789abcd /dev/vda2"
    ok "then the resize" test "${after[1]:-}" = "after btrfs filesystem resize max /mnt"
    ok "then the metadata made DUP, only where it is not" test "${after[2]:-}" = "after btrfs balance start -mconvert=dup,soft /mnt"
    ok "and nothing more" test "${#after[@]}" = 3
    no "no data rewritten, nothing forced" grep -qE -- ' -d| -f( |$)|--force' <<<"${after[*]}"
else
    skip "the installer's calls: no $INSTALLER (cargo build -p simurvan-installer)"
fi

# 3. The guard, on numbers.
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
G=$((1 << 30))
# Today's CI image (#191, run 48767192245): 3229 MiB, 2006 used, 3732 of
# files, metadata DUP (one chunk, two stripes, and system), sfs 1203.
rc_is "today's image is refused: DUP chunks and empty chunks" 1 root_image_guard $((3229 * MiB)) $((2006 * MiB)) $((3732 * MiB)) 2 $((1203 * MiB))
rc_is "today's sizes with no DUP are still refused (161 % of what btrfs uses)" 1 root_image_guard $((3229 * MiB)) $((2006 * MiB)) $((3732 * MiB)) 0 $((1203 * MiB))
rc_is "the expected image passes (2790 MiB, 1908 used)" 0 root_image_guard $((2790 * MiB)) $((1908 * MiB)) $((3732 * MiB)) 0 $((1203 * MiB))
rc_is "any DUP chunk is refused" 1 root_image_guard $((2790 * MiB)) $((1908 * MiB)) $((3732 * MiB)) 1
rc_is "data not compressed is refused (over 3/4 of the files)" 1 root_image_guard $((4000 * MiB)) $((2900 * MiB)) $((3732 * MiB)) 0
rc_is "3/4 of the files exactly passes" 0 root_image_guard $((3 * G)) $((3 * G)) $((4 * G)) 0
rc_is "3/2 of the use plus 64 MiB exactly passes" 0 root_image_guard $((1500 * MiB + 64 * MiB)) $((1000 * MiB)) $((3000 * MiB)) 0
rc_is "a byte more is refused" 1 root_image_guard $((1500 * MiB + 64 * MiB + 1)) $((1000 * MiB)) $((3000 * MiB)) 0
rc_is "10/7 of the use (mkfs.btrfs's 70 % rule) passes" 0 root_image_guard $((10000 * MiB / 7)) $((1000 * MiB)) $((3000 * MiB)) 0
rc_is "a small image is not judged by its empty chunks" 0 root_image_guard $((285 * MiB)) $((129 * MiB)) $((333 * MiB)) 0
# ADR 0233: the bound is the files the image holds, not the live root.
rc_is "the essential apps' image passes (CI d61fea2: 3629 MiB, 2525 used, 5044 of files, live root 1209)" 0 root_image_guard $((3629 * MiB)) $((2525 * MiB)) $((5044 * MiB)) 0 $((1209 * MiB))
rc_is "an image larger than its files and 64 MiB is refused" 1 root_image_guard $((1564 * MiB + 1)) $((1100 * MiB)) $((1500 * MiB)) 0 $((1209 * MiB))
rc_is "its files and 64 MiB exactly passes" 0 root_image_guard $((1564 * MiB)) $((1100 * MiB)) $((1500 * MiB)) 0
rc_is "a small image, mostly btrfs's own part, passes (23 MiB for 19 of files)" 0 root_image_guard $((23 * MiB)) $((12 * MiB)) $((19 * MiB)) 0
rc_is "a size that is no number is a wrong call" 2 root_image_guard "" $((1908 * MiB)) $((3732 * MiB)) 0
rc_is "a du that failed (text) is a wrong call" 2 root_image_guard $((2790 * MiB)) "du: cannot access" $((3732 * MiB)) 0
rc_is "a live root size that is no number is a wrong call" 2 root_image_guard 1 1 1 0 x
ok "the guard says why" bash -c 'source "$1"; root_image_guard $((3229 << 20)) $((2006 << 20)) $((3732 << 20)) 2 2>&1 >/dev/null | grep -q "DUP chunks"' _ "$ROOT/iso/root-image.sh"

# 4. A real image (btrfs-progs 7.3 or later).
progs=$(mkfs.btrfs --version 2>/dev/null | sed -n 's/.*btrfs-progs v\([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | head -n1)
read -r pmaj pmin <<<"${progs:-0 0}"
if ((have_installer == 0)); then
    skip "a real image: no installer"
elif ! command -v btrfs >/dev/null || ((pmaj < 7 || (pmaj == 7 && pmin < 3))); then
    skip "a real image: btrfs-progs 7.3 or later is needed (here: ${progs:-none})"
elif ! command -v "${CC:-cc}" >/dev/null; then
    skip "a real image: no C compiler for the mkfs-seed"
else
    # A root as the build stages it: text that compresses, random bytes
    # that do not, many small files, a pacman database.
    make_root() {
        local d=$1 i
        mkdir -p "$d"/{usr/bin,usr/lib,usr/share/doc,etc,var/log,var/cache/pacman/pkg,home,boot,var/lib/pacman/local/a-1-1}
        for ((i = 0; i < 300000; i++)); do printf 'line %d of a library that compresses as text does\n' "$i"; done >"$d/usr/lib/big.txt"
        head -c $((4 * MiB)) </dev/urandom >"$d/usr/lib/random.bin"
        for ((i = 0; i < 300; i++)); do printf 'doc %d\n' "$i" >"$d/usr/share/doc/f$i"; done
        printf 'simurvan\n' >"$d/etc/hostname"
        printf 'log\n' >"$d/var/log/pacman.log"
        printf 'vmlinuz\n' >"$d/boot/vmlinuz-linux"
        printf '%%NAME%%\na\n\n%%BUILDDATE%%\n1765000000\n' >"$d/var/lib/pacman/local/a-1-1/desc"
        find "$d" -mindepth 1 ! -path '*/var/lib/pacman/*' -exec touch -h -d @1700000000 {} +
    }
    make_root "$tmp/tree"
    all=$(du -sb -- "$tmp/tree" | cut -f1)
    bootb=$(du -sb -- "$tmp/tree/boot" | cut -f1)
    raw=0
    [[ $all =~ ^[0-9]+$ && $bootb =~ ^[0-9]+$ ]] && raw=$((all - bootb))
    ok "the root's size is measured" test "$raw" -gt 0
    shim=$(root_image_shim "$tmp")
    ok "the root is staged" root_image_stage "$tmp/tree" "$tmp/stage" "$INSTALLER" "$tmp/aside"
    ok "the fast image is built" root_image_build "$tmp/stage" "$tmp/fast.btrfs" "$INSTALLER" fast "$shim"
    ok "and again" root_image_build "$tmp/stage" "$tmp/again.btrfs" "$INSTALLER" fast "$shim"
    ok "the release image is built" root_image_build "$tmp/stage" "$tmp/release.btrfs" "$INSTALLER" release "$shim"
    ok "the same twice (0087), byte for byte" test "$(sha256sum <"$tmp/fast.btrfs" | cut -d' ' -f1)" = "$(sha256sum <"$tmp/again.btrfs" | cut -d' ' -f1)"
    ok "it is the install's file system" root_image_check "$tmp/fast.btrfs" "$INSTALLER"
    ok "the release one too" root_image_check "$tmp/release.btrfs" "$INSTALLER"
    read -r fsize fused fwritten fdata fmeta fsys fdup <<<"$(root_image_measure "$tmp/fast.btrfs")"
    read -r rsize rused _ _ _ _ rdup <<<"$(root_image_measure "$tmp/release.btrfs")"
    ok "root_image_measure reads it: sizes in bytes" bash -c '[[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ && $3 =~ ^[0-9]+$ && $4 =~ ^[0-9]+$ && $5 =~ ^[0-9]+$ && $6 =~ ^[0-9]+$ ]]' _ "${fsize:-}" "${fused:-}" "${fwritten:-}" "${fdata:-}" "${fmeta:-}" "${fsys:-}"
    ok "its chunks fit in the file" test $((${fdata:-0} + ${fmeta:-0} + ${fsys:-0})) -le "${fsize:-0}"
    ok "no DUP chunk, fast" test "${fdup:-x}" = 0
    ok "no DUP chunk, release" test "${rdup:-x}" = 0
    chunks=$(btrfs inspect-internal dump-tree -t chunk -- "$tmp/fast.btrfs" 2>/dev/null)
    ok "metadata chunks are single" grep -q 'type METADATA|single' <<<"$chunks"
    ok "system chunks are single" grep -q 'type SYSTEM|single' <<<"$chunks"
    ok "data chunks are single" grep -q 'type DATA|single' <<<"$chunks"
    no "and nothing is DUP" grep -q 'DUP' <<<"$chunks"
    # @ is the first subvolume made (256): its extents are zstd (type 3).
    ok "the data in @ is written compressed (zstd extents)" bash -c 'btrfs inspect-internal dump-tree -t 256 -- "$1" | grep -q "compression 3"' _ "$tmp/fast.btrfs"
    ok "btrfs uses under half the files' size ($((${fused:-0} >> 10)) of $((raw >> 10)) KiB)" test $((${fused:-0} * 2)) -lt "$raw"
    ok "release is no larger than fast in what btrfs uses" test "${rused:-1}" -le "${fused:-0}"
    ok "the guard passes it" root_image_guard "${fsize:-x}" "${fused:-x}" "$raw" "${fdup:-x}"
    ok "and the release one" root_image_guard "${rsize:-x}" "${rused:-x}" "$raw" "${rdup:-x}"
    # What the guard is for: mkfs.btrfs's defaults (metadata DUP) and an
    # image whose data is not compressed.
    : >"$tmp/dup.btrfs"
    mkfs.btrfs -f -q --label simurvan --rootdir "$tmp/stage" --compress zstd:6 --shrink "$tmp/dup.btrfs" >/dev/null 2>&1
    read -r dsize dused _ _ _ _ ddup <<<"$(root_image_measure "$tmp/dup.btrfs")"
    ok "mkfs.btrfs's default makes DUP chunks" test "${ddup:-0}" -gt 0
    rc_is "the guard refuses that image" 1 root_image_guard "${dsize:-x}" "${dused:-x}" "$raw" "${ddup:-x}"
    rm -f -- "$tmp/plain.btrfs"
    : >"$tmp/plain.btrfs"
    mkfs.btrfs -f -q --label simurvan --rootdir "$tmp/stage" -m single -d single --shrink "$tmp/plain.btrfs" >/dev/null 2>&1
    read -r psize pused _ _ _ _ pdup <<<"$(root_image_measure "$tmp/plain.btrfs")"
    rc_is "and an image whose data is not compressed" 1 root_image_guard "${psize:-x}" "${pused:-x}" "$raw" "${pdup:-x}"
    rm -f -- "$tmp/again.btrfs" "$tmp/dup.btrfs" "$tmp/plain.btrfs"
fi
no "root_image_measure refuses what is no btrfs" root_image_measure "$ROOT/README.md"

# 5. Step 7 on a loop device: the image's single metadata made DUP.
if ((have_installer == 0)); then
    skip "loop part: no installer"
elif ((EUID != 0)); then
    skip "loop part: not root"
elif ! command -v mkfs.btrfs >/dev/null || ! command -v losetup >/dev/null; then
    skip "loop part: no btrfs-progs or losetup"
else
    st=$tmp/loopstage
    mkdir -p "$st/@/etc" "$st/@/home" "$st/@/.snapshots" "$st/@/var/log" "$st/@/var/cache/pacman/pkg" "$st/@/boot" \
        "$st/@home" "$st/@snapshots" "$st/@log" "$st/@pkg"
    printf 'simurvan\n' >"$st/@/etc/hostname"
    for ((i = 0; i < 20000; i++)); do printf 'line %d of a file that compresses\n' "$i"; done >"$st/@/etc/big"
    sv=()
    for s in @ @home @snapshots @log @pkg; do sv+=(--subvol "rw:$s"); done
    img=$tmp/single.btrfs
    : >"$img"
    if ! mkfs.btrfs -f -q --label simurvan -m single -d single --rootdir "$st" --shrink "${sv[@]}" "$img" >/dev/null 2>&1; then
        skip "loop part: this mkfs.btrfs cannot write --rootdir --subvol single"
    elif ! btrfs inspect-internal dump-tree -t chunk -- "$img" 2>/dev/null | grep -q 'METADATA|single'; then
        FAIL=$((FAIL + 1))
        printf 'FAIL the loop image is not single\n'
    else
        size=$(stat -c %s -- "$img")
        sum=$(sha256sum <"$img" | cut -d' ' -f1)
        dev=$tmp/disk
        # Past the kernel's 256 MiB floor for a resize (ADR 0088's test).
        truncate -s $((size + 320 * MiB)) "$dev"
        ok "--block-image-write writes the single image" "$INSTALLER" --block-image-write "$img" "$sum" "$dev"
        new=$(cat /proc/sys/kernel/random/uuid)
        mapfile -t after < <("$INSTALLER" --block-image-after "$dev" "$tmp/mnt" "$new")
        read -r -a cmd <<<"${after[0]#before }"
        ok "btrfstune -M runs on the copy" "${cmd[@]}"
        if ! loop=$(losetup --find --show -- "$dev" 2>/dev/null); then
            loop=
            skip "loop part: no loop device here (an unprivileged container)"
        else
            mkdir -p "$tmp/mnt"
            if mount -t btrfs -o subvol=@,compress=zstd:1,noatime "$loop" "$tmp/mnt" 2>/dev/null; then
                df_before=$(btrfs filesystem df "$tmp/mnt")
                ok "before: metadata single, as written" grep -q '^Metadata, single' <<<"$df_before"
                for line in "${after[@]:1}"; do
                    read -r -a cmd <<<"${line#after }"
                    ok "step 7 runs: ${cmd[*]}" "${cmd[@]}"
                done
                df_after=$(btrfs filesystem df "$tmp/mnt")
                ok "after: metadata DUP, as step 4's mkfs.btrfs makes it" grep -q '^Metadata, DUP' <<<"$df_after"
                ok "after: system DUP" grep -q '^System, DUP' <<<"$df_after"
                no "after: no single metadata or system left" grep -qE '^(Metadata|System), single' <<<"$df_after"
                ok "after: data single, as before" grep -q '^Data, single' <<<"$df_after"
                ok "the files are there" test "$(cat "$tmp/mnt/etc/hostname")" = simurvan
                ok "and read back whole" test "$(wc -l <"$tmp/mnt/etc/big")" = 20000
                again=$("$INSTALLER" --block-image-after "$dev" "$tmp/mnt" "$new" | sed -n '3s/^after //p')
                read -r -a cmd <<<"$again"
                ok "a second balance (soft) has nothing to do and succeeds" "${cmd[@]}"
                umount -R "$tmp/mnt"
                ok "still a whole btrfs" btrfs check --readonly -- "$loop"
            else
                skip "loop part: btrfs does not mount here (no btrfs module)"
            fi
            losetup -d "$loop"
            loop=
        fi
    fi
fi

# 6. The wiring.
mi=$ROOT/iso/make-image.sh
ok "make-image.sh stops on any error (set -e, inherited)" bash -c 'grep -qx "set -Eeuo pipefail" "$1" && grep -qx "shopt -s inherit_errexit" "$1"' _ "$mi"
ok "make-image.sh measures every image" grep -qF 'measured=$(root_image_measure "$blk") || die' "$mi"
ok "and guards it" grep -qF 'root_image_guard "$size" "$used" "$raw" "$cdup" "$lsfs" || die' "$mi"
ok "and checks its divisors first" grep -qF '((raw > 0 && used > 0)) || die' "$mi"
ok "it prints the chunks by type and the DUP count" grep -q 'its chunks: data' "$mi"
ok "it prints the medium with and without the archives" grep -q 'without root.tar.zst and shared.list (S1d)' "$mi"
no "no measurement inside \$(( )) with a command in it" grep -qE '\$\(\([^)]*\$\((du|stat|btrfs)' "$mi"
ok "CI's Arch jobs run this test with btrfs-progs 7.3" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/adr_0090_test.sh) == *arch* ]] && grep -qw btrfs-progs "$1/tests/ci/arch-packages.txt"' _ "$ROOT"
ok "CI runs its loop part as root (a root file of tests/run, the installer built)" bash -c '[[ $(bash "$1/tests/run" --lanes-of tests/adr_0090_test.sh) == *root* ]] && grep -qF "cargo build --locked -p simurvan-installer" "$1/.github/workflows/ci.yml"' _ "$ROOT"

printf '%s passed, %s failed, %s skipped\n' "$PASS" "$FAIL" "$SKIP"
[[ $FAIL -eq 0 ]]
