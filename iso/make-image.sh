#!/usr/bin/env bash
# The system image on the ISO (ADR 0027 decision 3): the base system,
# installed once here from the same snapshot, so an install unpacks it
# instead of downloading it.
#
#   iso/make-image.sh LIVE TREE INSTALLER BASE_TXT PACMAN_CONF WORK PKGS
#
# LIVE      the live root mkarchiso built (work/x86_64/airootfs)
# TREE      the ISO's tree (work/iso); the image goes to TREE/simurvan/image
# INSTALLER simurvan-installer (--packages, --image-shared)
# BASE_TXT  installer/packages/base.txt
# PACMAN_CONF the live system's pacman.conf (its servers: this host's
#           mirrorlist, the snapshot's after packaging/use-snapshot.sh)
# WORK      scratch space (about 3 GB)
# PKGS      the ISO's own packages (simurvan, its keyring and snapshot,
#           quickshell, hyprland, plymouth, greetd, simurvan-nvim,
#           yaru-icon-theme, yay): installed into the image with what they need,
#           so the install's step 9 finds them there and downloads nothing
#
# Then it builds the block image of the same root (iso/root-image.sh, ADR
# 0087), checks it and says its size, how much of it btrfs uses, and its
# SHA-256; it measures its chunks and stops on a regression (ADR 0090:
# single, compressed, no more empty chunks than mkfs.btrfs leaves). The medium carries it as TREE/simurvan/image/root.btrfs when the
# ISO stays under its limit with it (root_image_carry: 2900 MiB fast, ADR
# 0088; under 2048 MiB by the release margin, ADR 0089): step 7 of the
# install then writes it to the disk as it is, and the live system boots
# from it too (ADR 0089, iso/live-root.sh): LIVE's airootfs.sfs is replaced
# by the live system's own layer over the image, so the medium carries the
# root once. The signed manifest covers both like every file of the tree.
# SIMURVAN_ISO_EXTRA_BYTES is what the ISO holds beyond TREE (iso/build.sh:
# the ESP image xorriso appends). Needs btrfs-progs 7.3 or later, a C
# compiler, mksquashfs and python3.
#
# SIMURVAN_ISO_COMPRESSION (iso/compression.sh, ADR 0037) sets the zstd
# level: 19 for release (the default), lower for a fast pull request build.
# The window (--long=27) is the same in both: the installer reads it.
#
# Writes root.tar.zst (the root without /boot and without the files LIVE
# holds byte for byte), boot.tar.zst, shared.list (those files, by
# SHA-256, copied from the live system at install and given the owner,
# mode and modification time they have here, their package's: the live
# root may hold the same bytes from another build, ADR 0049) and
# packages.txt; and,
# through iso/driver-cache.sh, the driver cache in TREE/simurvan/drivers
# (ADR 0045).
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly HERE
(($# == 7)) || { echo "usage: $0 LIVE TREE INSTALLER BASE_TXT PACMAN_CONF WORK PKGS" >&2; exit 2; }
live=$1 tree=$2 installer=$3 base=$4 conf=$5 work=$6 own=$7
say() { printf '==> %s\n' "$*"; }
die() { printf 'make-image: %s\n' "$*" >&2; exit 1; }
# shellcheck source=compression.sh disable=SC1091
source "$HERE/compression.sh"
# shellcheck source=image-lib.sh disable=SC1091
source "$HERE/image-lib.sh"
# shellcheck source=root-image.sh disable=SC1091
source "$HERE/root-image.sh"
# shellcheck source=live-root.sh disable=SC1091
source "$HERE/live-root.sh"
iso_compression "${SIMURVAN_ISO_COMPRESSION:-release}" || exit 2

[[ -d $live/usr && -d $tree ]] || die "no live root at $live or no ISO tree at $tree"
IFS= read -r -d '' work < <(realpath -zms -- "$work") || die "cannot resolve the ISO workspace"
if [[ $work == / ]] || ! root_image_work_check "$work"; then
    die "unsafe ISO workspace"
fi
out=$tree/simurvan/image tgt=$work/image-root
mapfile -t pkgs < <("$installer" --packages "$base")
((${#pkgs[@]} > 10)) || die "the package list is too short: ${pkgs[*]}"

say "image: downloading ${#pkgs[@]} packages and their dependencies"
bash "$HERE/../packaging/pacman-fetch.sh" --config "$conf" "${pkgs[@]}"
rm -rf -- "$tgt"
install -d -- "$tgt" "$out"
say "image: installing the base system into $tgt"
pacstrap -C "$conf" -c -G -M "$tgt" "${pkgs[@]}" >"$work/image-pacstrap.log" 2>&1 ||
    { tail -n 40 "$work/image-pacstrap.log" >&2; die "pacstrap failed"; }
own_files=()
for p in simurvan-keyring simurvan-snapshot quickshell hyprland plymouth greetd simurvan-nvim yaru-icon-theme yay simurvan; do
    f=$(image_own_package "$own" "$p") || die "cannot take the ISO's own $p package"
    own_files+=("$f")
done
pacstrap -C "$conf" -c -G -M -U "$tgt" "${own_files[@]}" >>"$work/image-pacstrap.log" 2>&1 ||
    { tail -n 40 "$work/image-pacstrap.log" >&2; die "installing the ISO's own packages failed"; }
pacman --root "$tgt" -Q >"$out/packages.txt"
for p in simurvan simurvan-keyring simurvan-snapshot quickshell hyprland plymouth greetd simurvan-nvim yaru-icon-theme yay; do
    grep -q "^$p " "$out/packages.txt" || die "$p is not in the image"
done
# Exactly these builds, not the snapshot's package of the same name
# (hyprland and greetd are in base.txt too, plymouth in the installer's
# base: Simurvan's builds replace Arch's).
for f in "${own_files[@]}"; do
    nv=$(pacman -Qp -- "$f") || die "cannot read $f"
    grep -qxF -- "$nv" "$out/packages.txt" || die "the image does not have $nv"
done

# The driver cache (ADR 0045): what the hardware table can give and the
# image lacks, from the same snapshot, beside the image on the medium.
"$HERE/driver-cache.sh" "$tgt" "$tree" "$installer" "$conf"

# What each machine makes for itself at install (steps::unpack): its pacman
# keyring and machine id. The cache and logs of this build, the initramfs
# built against this host, the copy of the kernel files the boot-backup
# hook made of it (the install makes its own in step 10), and scratch files
# are not the new system's (iso/image-lib.sh).
image_prune "$tgt" || die "cannot remove this build's leftovers from $tgt"
[[ -n $(compgen -G "$tgt/boot/vmlinuz-*") ]] || die "no kernel in $tgt/boot"

# Every user and group the image makes must be a user name the installer
# refuses: useradd makes a group named like the person, so a taken name
# stops the install at Create the user, after the disk was erased.
taken=()
while IFS=: read -r name _; do
    [[ -n $name ]] || continue
    "$installer" --check-username "$name" >/dev/null 2>&1 && taken+=("$name")
done < <(cat -- "$tgt/etc/passwd" "$tgt/etc/group")
((${#taken[@]} == 0)) || die "user names the image uses but the installer allows (add to answers::RESERVED): ${taken[*]}"

say "image: finding the files the live root already has"
"$installer" --image-shared "$tgt" "$live" "$work"
install -m644 "$work/shared.list" "$out/shared.list"
# Format 2 (each file's time): the installer refuses any other.
[[ $(head -n1 -- "$out/shared.list") == '# simurvan shared.list 2: '* ]] || die "shared.list is not format 2"

say "image: packing (zstd -$IMAGE_ZSTD_LEVEL, long window; $ISO_COMPRESSION)"
t0=$SECONDS
tar --xattrs --xattrs-include='*' --acls --numeric-owner \
    --anchored --no-wildcards -X "$work/shared.exclude" --exclude=./boot \
    -C "$tgt" -cf - . | zstd "-$IMAGE_ZSTD_LEVEL" -T0 --long=27 -q -o "$out/root.tar.zst"
tar --numeric-owner -C "$tgt/boot" -cf - . | zstd "-$IMAGE_ZSTD_LEVEL" -T0 --long=27 -q -o "$out/boot.tar.zst"
say "image: packed in $((SECONDS - t0)) s"

# The tar must not carry what the live system gives, nor /boot.
listed=$work/image-members
zstd -dc --long=27 "$out/root.tar.zst" | tar --quoting-style=literal -tf - >"$listed"
if grep -m1 -Fxf "$work/shared.exclude" "$listed"; then
    die "root.tar.zst carries a file shared.list also names"
fi
if grep -m1 -E '^\./boot(/|$)' "$listed"; then
    die "root.tar.zst carries /boot"
fi
if grep -m1 -E '^\./var/lib/simurvan/(\.boot\.(new|old)|boot)(/|$)' "$listed"; then
    die "root.tar.zst carries this build's copy of the kernel files (/var/lib/simurvan/boot)"
fi
# Every file of the built system is in exactly one of the two: the tar or
# shared.list. A file both lack would be missing from the installed system.
(cd "$tgt" && find . -mindepth 1 ! -type d ! -path './boot/*' | LC_ALL=C sort) >"$work/image-all"
LC_ALL=C sort -u "$listed" "$work/shared.exclude" | grep -v '/$' >"$work/image-covered"
missing=$(LC_ALL=C comm -23 "$work/image-all" "$work/image-covered" | head -n5)
[[ -z $missing ]] || die "files in neither root.tar.zst nor shared.list: $missing"
grep -qx './usr/bin/pacman' "$work/image-covered" || die "the image has no usr/bin/pacman"
say "image: $(du -h "$out/root.tar.zst" | cut -f1) root, $(du -h "$out/boot.tar.zst" | cut -f1) boot, $(($(wc -l <"$out/shared.list") - 1)) files from the live root, $(wc -l <"$out/packages.txt") packages"
# What the tar carries, biggest first (uncompressed), with the package that
# owns each: a jump in the ISO's size is read here, not guessed (ADR 0045).
say "image: the largest files the tar carries (MiB, owner)"
zstd -dc --long=27 "$out/root.tar.zst" | tar --quoting-style=literal -tvf - |
    awk '$1 ~ /^-/ {printf "%d\t%s\n", $3, substr($0, index($0, $6))}' | sort -rn | head -n 15 |
    while IFS=$'\t' read -r bytes path; do
        path=${path#./}
        printf '    %6d  %s  (%s)\n' "$((bytes / 1048576))" "$path" "$(image_owner "$tgt" "$path")"
    done || true
say "image: the tar by directory (MiB, top 12)"
zstd -dc --long=27 "$out/root.tar.zst" | tar --quoting-style=literal -tvf - |
    awk '$1 ~ /^-/ {p = substr($0, index($0, $6)); n = split(p, d, "/"); k = d[2] "/" d[3] "/" d[4]; a[k] += $3}
         END {for (k in a) printf "%d\t%s\n", a[k] / 1048576, k}' | sort -rn | head -n 12 |
    while IFS=$'\t' read -r mib dir; do printf '    %6d  %s\n' "$mib" "$dir"; done || true
# The built root stays for the block image below, which takes it.
rm -f -- "$listed" "$work/image-all" "$work/image-covered"

# The block image (ADR 0087, S1 of ADR 0086): the same root laid out as
# the install's btrfs and written as one file system image, its data
# compressed here (zstd, btrfs's own), the same file every time from the
# same packages. Built and measured on every ISO build. A fast build makes
# it twice and refuses two different images, then carries it when the ISO
# stays under its limit with it (ADR 0088; the archives above stay, the
# install's fallback until S1d). SIMURVAN_ROOT_IMAGE=0 leaves it out;
# SIMURVAN_ROOT_IMAGE_CARRY=0 builds it but leaves it off the medium.
# Every program the desktop runs is in the built root (ADR 0324): the
# install needs no network for any of them.
root_programs "$tgt" "$HERE/../packaging/programs.tsv" ||
    die "the built root is missing programs the desktop runs (packaging/programs.tsv)"
if [[ ${SIMURVAN_ROOT_IMAGE:-1} != 0 ]]; then
    blk=$work/root.btrfs stage=$work/root-image-stage
    rm -rf -- "$stage" "$work/root-image-boot"
    shim=$(root_image_shim "$work") || die "cannot build the block image's mkfs-seed"
    # Measured apart, each checked: inside $(( )) a failed du was an
    # arithmetic error, which bash takes as the end of this whole block
    # without set -e stopping the build (ISO E2E run 48739917805: the
    # block image of S1a was never built, the root was already removed).
    all=$(du -sb -- "$tgt" | cut -f1) || die "cannot measure the built root at $tgt"
    boot=$(du -sb -- "$tgt/boot" | cut -f1) || die "cannot measure $tgt/boot"
    [[ $all =~ ^[0-9]+$ && $boot =~ ^[0-9]+$ ]] || die "the built root's size is not a number: \"$all\" \"$boot\""
    raw=$((all - boot))
    root_image_stage "$tgt" "$stage" "$installer" "$work/root-image-boot" ||
        die "cannot lay the image's root out as subvolumes"
    say "image: writing the block image (mkfs.btrfs --rootdir, $ISO_COMPRESSION, $(mkfs.btrfs --version | sed -n 1p))"
    t0=$SECONDS
    root_image_build "$stage" "$blk" "$installer" "$ISO_COMPRESSION" "$shim" || die "mkfs.btrfs failed"
    took=$((SECONDS - t0))
    root_image_check "$blk" "$installer" || die "the block image is not the install's file system"
    sum=$(sha256sum <"$blk" | cut -d' ' -f1)
    size=$(stat -c %s -- "$blk")
    if [[ $ISO_COMPRESSION == fast ]]; then
        rm -f -- "$blk"
        root_image_build "$stage" "$blk" "$installer" "$ISO_COMPRESSION" "$shim" || die "mkfs.btrfs failed the second time"
        again=$(sha256sum <"$blk" | cut -d' ' -f1)
        [[ $again == "$sum" ]] || die "the block image is not the same twice: $sum, then $again"
        twice="the same twice"
    else
        twice="built once"
    fi
    # What btrfs uses of it (bytes_used), what of the file is written (the
    # rest are holes here: chunks mkfs.btrfs allocated and left empty, zeros
    # on the medium) and what its chunks take (ADR 0089, ADR 0090). Each
    # measured and checked apart, never inside $(( )) unchecked.
    measured=$(root_image_measure "$blk") || die "cannot measure the block image"
    read -r msize used written cdata cmeta csys cdup <<<"$measured"
    [[ $msize == "$size" && $cdup =~ ^[0-9]+$ ]] || die "the block image measures \"$measured\", not its size $size"
    # Divisors below: never zero (an arithmetic error would end this block).
    ((raw > 0 && used > 0)) || die "the block image uses $used bytes for $raw bytes of files"
    say "image: block image $((size >> 20)) MiB ($((used >> 20)) MiB of it used by btrfs, $((written >> 20)) MiB written, the rest empty chunks) for $((raw >> 20)) MiB of files (written in $took s), sha256 $sum, $twice"
    say "image: its chunks: data $((cdata >> 20)) MiB, metadata $((cmeta >> 20)) MiB, system $((csys >> 20)) MiB, $cdup DUP; btrfs uses $((used * 100 / raw)) % of the files' size, the image is $((size * 100 / used)) % of what it uses"
    lsfs=$(stat -c %s -- "$tree/arch/x86_64/airootfs.sfs" 2>/dev/null) || lsfs=''
    [[ -z $lsfs || $lsfs =~ ^[0-9]+$ ]] || lsfs=''
    root_image_guard "$size" "$used" "$raw" "$cdup" "$lsfs" || die "the block image regressed (ADR 0090; the figures above)"
    # ADR 0088 decision 6, ADR 0089: on the medium when it fits, for step 7
    # and for the live root, which then stands on it (iso/live-root.sh).
    if [[ ${SIMURVAN_ROOT_IMAGE_CARRY:-1} != 0 ]]; then
        held=$(du -sb -- "$tree" | cut -f1) || die "cannot measure the ISO's tree at $tree"
        sfs=$(stat -c %s -- "$tree/arch/x86_64/airootfs.sfs") || die "no live root image at $tree/arch/x86_64/airootfs.sfs"
        extra=${SIMURVAN_ISO_EXTRA_BYTES:-0}
        tarb=$(stat -c %s -- "$out/root.tar.zst") || die "no $out/root.tar.zst"
        [[ $held =~ ^[0-9]+$ && $sfs =~ ^[0-9]+$ && $extra =~ ^[0-9]+$ && $tarb =~ ^[0-9]+$ ]] ||
            die "the ISO's size so far is not a number: \"$held\" \"$sfs\" \"$extra\" \"$tarb\""
        # The release margin under the block image's 2048 MiB release bound
        # (ADR 0089, iso/driver-cache.conf), for a release.
        relmargin=$(
            # shellcheck source=driver-cache.conf disable=SC1091
            source "$HERE/driver-cache.conf"
            printf '%s\n' "$ISO_MARGIN_MIB"
        ) || die "cannot read the release margin (iso/driver-cache.conf)"
        # First with no layer at all: when even that does not fit, the
        # layer is not built (its time is the build's, mksquashfs xz).
        bare=$((held - sfs + extra))
        rc=0
        verdict=$(root_image_carry "$ISO_COMPRESSION" "$bare" "$size" "$relmargin") || rc=$?
        ((rc < 2)) || die "cannot decide whether the block image goes on the medium"
        layer=$work/live-layer.sfs lsize=0 laid="without the layer (not built)"
        if ((rc == 0)); then
            say "image: the live system's own layer over the block image (ADR 0089)"
            counts=$(live_layer_build "$live" "$stage/@" "$work" "$layer") || die "cannot build the live system's layer over the block image"
            say "image: live layer: $counts"
            lsize=$(stat -c %s -- "$layer") || die "no $layer"
            [[ $lsize =~ ^[0-9]+$ ]] || die "the layer's size is not a number: \"$lsize\""
            laid="with the layer"
            rc=0
            verdict=$(root_image_carry "$ISO_COMPRESSION" "$((bare + lsize))" "$size" "$relmargin") || rc=$?
            ((rc < 2)) || die "cannot decide whether the block image goes on the medium"
            verdict="$verdict (the live root: a layer of $((lsize >> 20)) MiB over it in place of the whole live root, $((sfs >> 20)) MiB)"
        else
            verdict="$verdict (even with no live root of its own beside it: the live root over it would replace $((sfs >> 20)) MiB)"
        fi
        say "image: $verdict"
        # For S1d (ADR 0089): what the archive takes, read with the verdict.
        say "image: root.tar.zst is $((tarb >> 20)) MiB of it; S1d removes it and shared.list"
        # ADR 0090: the medium with the image, with and without the archives
        # S1d removes (shared.list is a few hundred KiB), and the limits.
        slist=$(stat -c %s -- "$out/shared.list") || die "no $out/shared.list"
        [[ $slist =~ ^[0-9]+$ ]] || die "the size of shared.list is not a number: \"$slist\""
        with=$((bare + size + lsize + (${ROOT_IMAGE_MARGIN_MIB:-64} << 20)))
        without=$((with - tarb - slist))
        say "image: the medium with the block image, $laid: about $((with >> 20)) MiB, $((without >> 20)) MiB without root.tar.zst and shared.list (S1d); limits 2900 MiB fast, $((2048 - relmargin)) MiB release"
        if ((rc == 0)); then
            install -m644 -- "$blk" "$out/root.btrfs" || die "cannot put the block image on the medium"
            [[ $(sha256sum <"$out/root.btrfs" | cut -d' ' -f1) == "$sum" ]] ||
                die "the block image on the medium is not the one checked"
            live_layer_swap "$tree" "$layer" || die "cannot make the live root stand on the block image"
            install -m644 -- "$work/live-layer/from-image.list" "$work/live-from-image.list"
            say "image: the live system boots from the block image: $LIVE_LAYER_MARK says $(cat -- "$tree/$LIVE_LAYER_MARK")"
        else
            rm -f -- "$work/live-from-image.list"
        fi
        rm -rf -- "$layer" "$work/live-layer" "$work/live-layer.log"
    else
        say "image: the block image stays off the medium (SIMURVAN_ROOT_IMAGE_CARRY=0)"
    fi
    rm -rf -- "$blk" "$stage" "$work/root-image-boot" "$work/mkfs-seed.so"
fi
rm -rf -- "$tgt" "$listed" "$work/image-all" "$work/image-covered"
