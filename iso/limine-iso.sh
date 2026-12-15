#!/usr/bin/env bash
# Put Limine in place of systemd-boot on the ISO (ADR 0021, amendment of
# 2026-12-01). iso/build.sh runs it between mkarchiso's two passes, after
# mkarchiso has written its systemd-boot entries (UUID filled in) and its
# ESP image, and before the medium's manifest is made.
#
#   iso/limine-iso.sh TREE EFIBOOT LIMINE_SHARE WALLPAPER LIMINE
#
# TREE          the ISO 9660 tree (mkarchiso's work/iso)
# EFIBOOT       the ESP image firmware starts (mkarchiso's work/efiboot.img)
# LIMINE_SHARE  /usr/share/limine of the pinned limine package
# WALLPAPER     Simurvan's menu wallpaper (system/usr/share/simurvan/boot/limine.png)
# LIMINE        the `limine` program of that same package (/usr/bin/limine)
#
# Writes EFI/BOOT/limine.conf from TREE/loader/entries/*.conf (the entries
# of ADR 0026, one source), replaces EFI/BOOT/BOOT{X64,IA32}.EFI with
# Limine's, adds limine/simurvan.png and removes loader/, in TREE and in
# EFIBOOT alike, then reads EFIBOOT back. Needs mtools and b2sum.
#
# The hash chain (ADR 0147): every file limine.conf names carries its
# BLAKE2b (`path: boot():/...#<hash>`), and the BLAKE2b of limine.conf is
# enrolled into each EFI binary (`limine enroll-config`), so Limine refuses
# to start a medium whose config, kernel, initramfs or wallpaper was changed
# after the build. Nothing after this step may change those files: the
# kernel and initramfs are mkarchiso's first pass's, and the medium's
# manifest, made after this, covers the enrolled binaries (ADR 0025).

set -Eeuo pipefail
shopt -s inherit_errexit nullglob

die() { printf 'limine-iso: %s\n' "$*" >&2; exit 1; }
(($# == 5)) || die "usage: limine-iso.sh TREE EFIBOOT LIMINE_SHARE WALLPAPER LIMINE"
TREE=$1 IMG=$2 SHARE=$3 WALL=$4 TOOL=$5
export MTOOLS_SKIP_CHECK=1
for c in mcopy mtype mmd mdeltree mdir; do
    command -v "$c" >/dev/null || die "$c not found (install mtools)"
done
command -v b2sum >/dev/null || die "b2sum not found (coreutils)"
[[ -x $TOOL ]] || die "no limine program at $TOOL"
# shellcheck source=limine-hash.sh disable=SC1091
source "$(dirname -- "${BASH_SOURCE[0]}")/limine-hash.sh"
[[ -d $TREE/loader/entries ]] || die "no systemd-boot entries in $TREE/loader/entries (did mkarchiso run its UEFI boot mode?)"
[[ -f $IMG ]] || die "no ESP image at $IMG"
[[ -s $WALL ]] || die "no wallpaper at $WALL"

# Simurvan's look in Limine's menu (Zafaran night, ADR 0176): the same values as LOOK in
# crates/simurvan-system/src/limine.rs (tests/iso_limine_test.sh compares),
# the wallpaper with its hash (ADR 0147; a wallpaper that does not match is
# skipped, never a panic).
wall_b2=$(limine_b2 "$WALL") || die "cannot hash $WALL"
LOOK='interface_branding:
interface_branding_colour: B4AFA5
interface_help_hidden: yes
interface_help_colour: B4AFA5
interface_help_colour_bright: D9B66C
wallpaper: boot():/limine/simurvan.png#'"$wall_b2"'
wallpaper_style: centered
backdrop: 1A1D24
term_foreground: D9B66C
term_foreground_bright: F0D79C
term_background: FF1A1D24
term_palette: 1A1D24;E07A6A;8FBF9A;E3A15A;D9B66C;A8894A;B4AFA5;E9E4DA
term_palette_bright: B4AFA5;E07A6A;8FBF9A;F0D79C;F0D79C;D9B66C;7FB8B0;F7F3EA
terse: yes'

conf=$(mktemp)
grubcfg=$(mktemp)
enrolled=$(mktemp -d)
trap 'rm -rf -- "$conf" "$conf.back" "$grubcfg" "$enrolled"' EXIT
# The same entries as a GRUB menu, read by tools that start an ISO through
# their own GRUB instead of its firmware loader: Ventoy (its GRUB2 mode, and
# its fallback when normal mode cannot chain-load Limine), and GRUB-based
# multiboot sticks (loopback.cfg). Nothing on the ISO runs GRUB itself; the
# live initramfs then finds the ISO file (hooks/simurvan-medium).
{
    printf '%s\n' '# Simurvan live ISO, written by iso/limine-iso.sh: the Limine entries for' \
        '# GRUB-based USB tools (Ventoy, loopback.cfg). Limine boots the ISO itself.' \
        'set default=0' 'set timeout=3'
} >"$grubcfg"
{
    printf '%s\n' '# Simurvan live ISO (ADR 0021, 0026), written by iso/build.sh from' \
        '# iso/profile/efiboot/loader/entries. Nothing shows; a key pressed in the' \
        '# first second opens the menu.' \
        'timeout: 1' 'quiet: yes'
    # An enrolled config turns Limine's editor off by default; the ISO
    # keeps it, so a kernel option (nomodeset) can still be added at the
    # menu (ADR 0021 amendment of 2026-12-01; ADR 0147 decision 3). What
    # is typed there is the person's at the keyboard, never the medium's.
    printf '%s\n' '# The editor stays on with the config hash enrolled (ADR 0147).' 'editor_enabled: yes'
    printf '%s\n' "$LOOK"
} >"$conf"

entries=("$TREE"/loader/entries/*.conf)
loaded=()
((${#entries[@]})) || die "no entries in $TREE/loader/entries"
mapfile -t entries < <(printf '%s\n' "${entries[@]}" | LC_ALL=C sort)
for e in "${entries[@]}"; do
    title=$(sed -n 's/^title[[:space:]]\{1,\}//p' "$e")
    linux=$(sed -n 's/^linux[[:space:]]\{1,\}//p' "$e")
    options=$(sed -n 's/^options[[:space:]]\{1,\}//p' "$e")
    options=${options%"${options##*[![:space:]]}"}
    mapfile -t initrds < <(sed -n 's/^initrd[[:space:]]\{1,\}//p' "$e")
    [[ -n $title && -n $linux && -n $options ]] || die "${e##*/}: needs title, linux and options"
    (($(grep -c '^linux[[:space:]]' "$e") == 1)) || die "${e##*/}: more than one linux line"
    [[ $title != *[/\\#]* ]] || die "${e##*/}: title '$title' has a character Limine reads as a path"
    ! grep -qE "%[A-Z_]+%" -- "$e" || die "${e##*/}: a placeholder is left: $(grep -oE "%[A-Z_]+%" -- "$e" | head -n1)"
    [[ -f $TREE/${linux#/} ]] || die "${e##*/}: $linux is not on the ISO"
    # Each file with its BLAKE2b (ADR 0147): Limine loads it only if it
    # still hashes so, in the ESP image as in the tree (read back below).
    h=$(limine_b2 "$TREE/${linux#/}") || die "cannot hash $linux"
    printf '\n/%s\n    protocol: linux\n    path: boot():/%s#%s\n' "$title" "${linux#/}" "$h" >>"$conf"
    loaded+=("${linux#/}")
    for i in "${initrds[@]}"; do
        [[ -f $TREE/${i#/} ]] || die "${e##*/}: $i is not on the ISO"
        h=$(limine_b2 "$TREE/${i#/}") || die "cannot hash $i"
        printf '    module_path: boot():/%s#%s\n' "${i#/}" "$h" >>"$conf"
        loaded+=("${i#/}")
    done
    printf '    cmdline: %s\n' "$options" >>"$conf"
    {
        printf '\nmenuentry "%s" {\n' "$title"
        printf '    linux /%s %s\n' "${linux#/}" "$options"
        printf '    initrd'
        for i in "${initrds[@]}"; do printf ' /%s' "${i#/}"; done
        printf '\n}\n'
    } >>"$grubcfg"
done

# Limine's binaries for every UEFI architecture the ISO carries. archiso
# names them BOOTx64.EFI and BOOTIA32.EFI, Limine BOOTX64.EFI and
# BOOTIA32.EFI; the names on the ISO are kept (FAT ignores case).
bins=()
for b in "$TREE"/EFI/BOOT/[Bb][Oo][Oo][Tt]*.[Ee][Ff][Ii]; do
    name=${b##*/}
    [[ -s $SHARE/${name^^} ]] || die "the ISO has EFI/BOOT/$name but limine ships no $SHARE/${name^^}"
    bins+=("$name")
done
[[ " ${bins[*]^^} " == *' BOOTX64.EFI '* ]] || die "no EFI/BOOT/BOOTX64.EFI in $TREE"

# The config's own BLAKE2b goes into each binary, by the pinned package's
# own limine enroll-config, and is read back: the enrolled copy differs
# from the package's binary in those 128 bytes alone.
conf_b2=$(limine_b2 "$conf") || die "cannot hash limine.conf"
for name in "${bins[@]}"; do
    src=$SHARE/${name^^}
    [[ $(limine_enrolled "$src" 2>/dev/null) == "$LIMINE_B2_NONE" ]] ||
        die "$src has no empty config hash to enroll into (not Limine's, or enrolled already)"
    install -m644 -- "$src" "$enrolled/$name"
    "$TOOL" enroll-config --quiet "$enrolled/$name" "$conf_b2" || die "limine enroll-config failed on $name"
    [[ $(limine_enrolled "$enrolled/$name") == "$conf_b2" ]] || die "$name does not hold the config's BLAKE2b after enroll-config"
    limine_same_but_enrolled "$enrolled/$name" "$src" || die "enroll-config changed more of $name than its config hash"
done

# The ISO 9660 tree.
for name in "${bins[@]}"; do install -m644 -- "$enrolled/$name" "$TREE/EFI/BOOT/$name"; done
install -m644 -- "$conf" "$TREE/EFI/BOOT/limine.conf"
install -D -m644 -- "$WALL" "$TREE/limine/simurvan.png"
install -D -m644 -- "$grubcfg" "$TREE/boot/grub/grub.cfg"
install -D -m644 -- "$grubcfg" "$TREE/boot/grub/loopback.cfg"
rm -rf -- "$TREE/loader"
# The config is whole: every file it names is pinned, and pinned right.
pinned=$(limine_conf_pinned "$TREE/EFI/BOOT/limine.conf" "$TREE") || die "the written limine.conf is not pinned: $pinned"

# The ESP image.
for name in "${bins[@]}"; do mcopy -o -i "$IMG" "$enrolled/$name" "::/EFI/BOOT/$name"; done
mcopy -o -i "$IMG" "$conf" ::/EFI/BOOT/limine.conf
mdir -i "$IMG" ::/limine >/dev/null 2>&1 || mmd -i "$IMG" ::/limine
mcopy -o -i "$IMG" "$WALL" ::/limine/simurvan.png
if mdir -i "$IMG" ::/loader >/dev/null 2>&1; then mdeltree -i "$IMG" ::/loader; fi

# Read the ESP image back: what firmware starts is what was meant.
same() { mtype -i "$IMG" "::/$1" >"$conf.back" 2>/dev/null && cmp -s -- "$conf.back" "$2"; }
for name in "${bins[@]}"; do same "EFI/BOOT/$name" "$enrolled/$name" || die "the ESP image's EFI/BOOT/$name is not Limine's with the config's hash enrolled"; done
same EFI/BOOT/limine.conf "$conf" || die "the ESP image's limine.conf is not the one written"
same limine/simurvan.png "$WALL" || die "the ESP image's wallpaper is not Simurvan's"
! mdir -i "$IMG" ::/loader >/dev/null 2>&1 || die "systemd-boot's loader/ is still in the ESP image"
# Every kernel and initramfs the entries load, as hashed from the tree. (The
# list is kept from the entries: loader/ is gone by now, and reading the
# entries here again read nothing, so this check did not run before.)
for f in "${loaded[@]}"; do
    same "$f" "$TREE/$f" || die "the ESP image's $f differs from the ISO's (Limine reads it from there, and its hash is the tree's)"
done
printf 'limine-iso: %s with %d entries, %d files pinned, BLAKE2b %s… enrolled in %s\n' \
    "EFI/BOOT/limine.conf" "${#entries[@]}" "$pinned" "${conf_b2:0:16}" "${bins[*]}"
