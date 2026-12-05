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
#           quickshell, hyprland, plymouth, greetd): installed into the image
#           with what they need, so the install's step 9 finds them there and
#           downloads nothing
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
iso_compression "${SIMURVAN_ISO_COMPRESSION:-release}" || exit 2

[[ -d $live/usr && -d $tree ]] || die "no live root at $live or no ISO tree at $tree"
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
for p in simurvan-keyring simurvan-snapshot quickshell hyprland plymouth greetd simurvan; do
    f=$(compgen -G "$own/$p-[0-9]*.pkg.tar.zst" | sort | tail -n1) || die "no $p package in $own"
    own_files+=("$f")
done
pacstrap -C "$conf" -c -G -M -U "$tgt" "${own_files[@]}" >>"$work/image-pacstrap.log" 2>&1 ||
    { tail -n 40 "$work/image-pacstrap.log" >&2; die "installing the ISO's own packages failed"; }
pacman --root "$tgt" -Q >"$out/packages.txt"
for p in simurvan simurvan-keyring simurvan-snapshot quickshell hyprland plymouth greetd; do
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
rm -rf -- "$tgt" "$listed" "$work/image-all" "$work/image-covered"
