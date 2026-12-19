# shellcheck shell=bash
# What iso/make-image.sh does to the built system before it packs it, and
# how it names a file's package; sourced by it and by tests/iso_test.sh.
#
# image_prune TGT  removes from TGT (the image's root) what this build left
#   that is not the new system's: its pacman keyring and machine id (each
#   machine makes its own at install, steps::unpack), the package cache,
#   logs and scratch files, the initramfs built against this host, and the
#   copy of the kernel files that Simurvan's 95-simurvan-boot-backup hook
#   made when a later transaction of the build ran mkinitcpio again
#   (/var/lib/simurvan/boot and its half-swapped .boot.new and .boot.old,
#   simurvan-system boot.rs). That copy is the host's vmlinuz, initramfs
#   and microcode, about 57 MiB that pack to nearly as much, and the
#   install makes its own in step 10 (`simurvan boot backup`) from the
#   machine's own initramfs. Since Simurvan's Plymouth is installed with
#   the ISO's own packages (ADR 0049) its usr/lib/initcpio files fire the
#   hook in that transaction; before, nothing there did.
#
# image_owner TGT PATH  prints the package of TGT that owns PATH (relative
#   to TGT's root, with or without a leading ./ or /), or "no package".
#   pacman -Qo with --root wants the file as it is on this machine, under
#   TGT: a path outside the root is never anyone's.
#
# image_own_package DIR NAME  prints the one build of the ISO's own package
#   NAME in DIR (NAME-<version>...pkg.tar.zst), or says why not and fails:
#   none, or more than one. A build directory holds one build of each;
#   with two, picking one by its file name took simurvan-0.9.0 over
#   simurvan-0.10.0 (lexical order), and the image is never a guess
#   (audit SH-L4).

image_prune() {
    local tgt=$1
    [[ -n $tgt && -d $tgt ]] || { printf 'image_prune: no root at "%s"\n' "$tgt" >&2; return 1; }
    rm -rf -- "$tgt/etc/pacman.d/gnupg" "$tgt/etc/machine-id" \
        "$tgt/var/lib/simurvan/boot" "$tgt/var/lib/simurvan/.boot.new" "$tgt/var/lib/simurvan/.boot.old" || return 1
    local d
    for d in var/cache/pacman/pkg var/log tmp var/tmp; do
        [[ -d $tgt/$d ]] || continue
        find "$tgt/$d" -mindepth 1 -delete || return 1
    done
    rm -f -- "$tgt"/boot/initramfs-*.img
}

image_owner() {
    local tgt=$1 path=${2#./} owner
    path=${path#/}
    owner=$(pacman --root "$tgt" -Qoq -- "$tgt/$path" 2>/dev/null | head -n1) || true
    printf '%s\n' "${owner:-no package}"
}

image_own_package() {
    local dir=$1 name=$2
    local -a found=()
    mapfile -t found < <(compgen -G "$dir/$name-[0-9]*.pkg.tar.zst")
    case ${#found[@]} in
        1) printf '%s\n' "${found[0]}" ;;
        0) printf 'no %s package in %s\n' "$name" "$dir" >&2; return 1 ;;
        *) printf 'more than one %s package in %s (keep one build): %s\n' "$name" "$dir" "${found[*]##*/}" >&2; return 1 ;;
    esac
}
