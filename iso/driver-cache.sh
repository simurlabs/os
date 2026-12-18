#!/usr/bin/env bash
# The driver cache on the ISO (ADR 0045, ADR 0042 H2c): the packages the
# hardware table can give, with the dependencies the system image lacks, so
# an install from the image (which downloads nothing) gets a machine's
# drivers too. Called by iso/make-image.sh with the image's root still
# whole (its pacman database says what the image holds).
#
#   iso/driver-cache.sh IMAGE_ROOT TREE INSTALLER PACMAN_CONF
#
# IMAGE_ROOT  the built image (its local and sync databases)
# TREE        the ISO's tree; the cache goes to TREE/simurvan/drivers
# INSTALLER   simurvan-installer (--table-packages)
# PACMAN_CONF the snapshot's pacman.conf the image was installed with
#
# iso/driver-cache.conf names what is left out (LEAVE_OUT: chosen when the
# ISO had to fit a 2 GiB GitHub release file, ADR 0045; the first boot with
# a network installs it) and the
# most the cache may weigh (CACHE_MAX_MIB). Every file is Arch's own, from
# the snapshot, beside its packager's signature, each signature checked
# here; nothing lib32-. The cache is proved here: for each package of the
# table, pacman resolves its files onto the image with no repository at
# all; and each package LEAVE_OUT names resolves onto the image from the
# snapshot, as the first boot with a network will install it. The medium's signed manifest (iso/build.sh) then covers each file.
set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
readonly HERE
(($# == 4)) || { echo "usage: $0 IMAGE_ROOT TREE INSTALLER PACMAN_CONF" >&2; exit 2; }
tgt=$1 tree=$2 installer=$3 conf=$4
say() { printf '==> drivers: %s\n' "$*"; }
die() { printf 'driver-cache: %s\n' "$*" >&2; exit 1; }
# shellcheck source=driver-cache.conf disable=SC1091
source "$HERE/driver-cache.conf"
# tests/driver_cache_test.sh lowers it to see the refusal.
CACHE_MAX_MIB=${SIMURVAN_DRIVER_CACHE_MAX_MIB:-${CACHE_MAX_MIB:-}}
[[ -n ${LEAVE_OUT:-} && ${CACHE_MAX_MIB:-} =~ ^[0-9]+$ ]] || die "iso/driver-cache.conf lacks LEAVE_OUT or CACHE_MAX_MIB"
[[ -d $tgt/var/lib/pacman/local && -d $tgt/var/lib/pacman/sync ]] || die "no pacman database in $tgt"
# shellcheck source=../packaging/snapshot.conf disable=SC1091
source "$HERE/../packaging/snapshot.conf"

out=$tree/simurvan/drivers
rm -rf -- "$out"
install -d -- "$out"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

mapfile -t all < <("$installer" --table-packages x86_64)
((${#all[@]} > 5)) || die "the hardware table gives too few packages: ${all[*]}"
declare -A held=() given=()
while read -r p; do held[$p]=1; done < <(pacman --root "$tgt" -Qq)
want=()
for p in "${all[@]}"; do
    given[$p]=1
    [[ " $LEAVE_OUT " == *" $p "* || -n ${held[$p]:-} ]] && continue
    want+=("$p")
done
for p in $LEAVE_OUT; do
    [[ -n ${given[$p]:-} ]] || die "LEAVE_OUT names $p, which no row of the table gives"
done
((${#want[@]})) || die "nothing to cache: the image holds every package of the table"
# What is left out installs on the first boot with a network, from this
# same snapshot (decision 4): pacman must resolve each onto the image here
# (nothing is downloaded), so a package the snapshot lacks or one that
# conflicts with the image turns the build red, not a machine's first boot.
for p in $LEAVE_OUT; do
    pacman --config "$conf" --root "$tgt" -Sp --print-format '%n' -- "$p" >/dev/null 2>"$tmp/err" ||
        die "$p (left out, for the first boot with a network) does not resolve onto the image from the snapshot: $(tr '\n' ' ' <"$tmp/err")"
done

say "downloading ${#want[@]} packages and what the image lacks of their dependencies"
bash "$HERE/../packaging/pacman-fetch.sh" --config "$conf" --root "$tgt" \
    --cachedir "$out" --gpgdir /etc/pacman.d/gnupg "${want[@]}"

# What each package needs beside the image, by pacman itself.
{
    printf '# Simurvan driver cache (ADR 0045)\nformat 1\nsnapshot %s\n' "$SNAPSHOT"
} >"$tmp/head"
: >"$tmp/packages"
: >"$tmp/needs"
for p in "${want[@]}"; do
    pacman --config "$conf" --root "$tgt" -Sp --print-format '%n %f' -- "$p" >"$tmp/one" ||
        die "pacman cannot resolve $p on the image"
    names=()
    mine=''
    while read -r n f; do
        [[ -n $n && -n $f ]] || continue
        [[ $n != lib32-* ]] || die "$p brings $n: nothing lib32- in the cache"
        [[ " $LEAVE_OUT " != *" $n "* ]] || die "$p brings $n, which LEAVE_OUT leaves out: add $p to LEAVE_OUT in iso/driver-cache.conf (it then installs on the first boot with a network, with $n)"
        [[ -s $out/$f ]] || die "$f ($n, for $p) was not downloaded"
        [[ -s $out/$f.sig ]] || die "$f has no signature beside it"
        printf 'package %s %s\n' "$n" "$f" >>"$tmp/packages"
        names+=("$n")
        [[ $n == "$p" ]] && mine=1
    done <"$tmp/one"
    [[ -n $mine ]] || die "pacman's list for $p does not name $p"
    printf 'needs %s %s\n' "$p" "$(printf '%s\n' "${names[@]}" | LC_ALL=C sort -u | paste -sd' ')" >>"$tmp/needs"
done
{
    cat -- "$tmp/head"
    LC_ALL=C sort -u -- "$tmp/packages"
    LC_ALL=C sort -- "$tmp/needs"
} >"$out/index.txt"

# Only the files the index names, each with its signature.
mapfile -t files < <(awk '$1 == "package" { print $3 }' "$out/index.txt")
declare -A keep=()
for f in "${files[@]}"; do keep[$f]=1; done
for f in "$out"/*; do
    b=${f##*/}
    [[ $b == index.txt || -n ${keep[${b%.sig}]:-} ]] || rm -f -- "$f"
done

# Every signature, by Arch's keyring (pacman checked them as it
# downloaded; this says so on the record).
for f in "${files[@]}"; do
    pacman-key --verify "$out/$f.sig" "$out/$f" >/dev/null 2>&1 ||
        die "$f: its signature does not verify against Arch's keyring"
done

# Proved: each package's files install onto the image with no repository.
printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\nLocalFileSigLevel = Required\n' >"$tmp/norepo.conf"
declare -A file_of=()
while read -r kind n f; do
    [[ $kind == package ]] && file_of[$n]=$f
done <"$tmp/packages"
while read -r kind top rest; do
    [[ $kind == needs ]] || continue
    # The needs line names the package itself among its files (checked
    # above), so each file is given once: pacman refuses a duplicate.
    paths=()
    for n in $rest; do
        paths+=("$out/${file_of[$n]}")
    done
    pacman --config "$tmp/norepo.conf" --root "$tgt" --dbpath "$tgt/var/lib/pacman" \
        --gpgdir /etc/pacman.d/gnupg -Up --print-format '%n' -- "${paths[@]}" >/dev/null 2>"$tmp/err" ||
        die "$top does not install onto the image from the cache alone: $(tr '\n' ' ' <"$tmp/err")"
done <"$tmp/needs"

bytes=$(du -cb -- "$out"/* | awk 'END { print $1 }')
mib=$(((bytes + (1 << 20) - 1) >> 20))
((mib <= CACHE_MAX_MIB)) ||
    die "the cache is $mib MiB, over its CACHE_MAX_MIB of $CACHE_MAX_MIB (iso/driver-cache.conf, ADR 0045)"
say "${#files[@]} packages for ${#want[@]} of the table's, $mib MiB (at most $CACHE_MAX_MIB); left out for the first boot: $LEAVE_OUT"
