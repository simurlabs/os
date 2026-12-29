#!/usr/bin/env bash
# What a hardware kernel build must have made before it is published (ADR
# 0068 decision 4), checked on the packages themselves:
#
#   packaging/hardware-kernels/verify.sh RECIPE PACKAGE_FILE...
#
# - exactly the recipe's two packages, at its version;
# - the kernel release ends in the recipe's own suffix (-t2, -surface), so
#   its modules never share the stock linux's directory, and `pkgbase`
#   names the recipe (mkinitcpio names the boot files after it);
# - the boot image carries the x86 boot protocol's signature (HdrS at
#   0x202), the check `simurvan update` holds every Limine kernel to;
# - the modules the internal keyboard needs before the disk is unlocked
#   are built, each a module file or built into the kernel (its
#   modules.builtin); the hardware table's row for the kernel puts the
#   same list in the initramfs (ADR 0068 decision 4);
# - the headers build a module: a one-file module is compiled against
#   them and its vermagic is the kernel's release. DKMS (NVIDIA's DKMS
#   driver on these machines, ADR 0068) needs exactly that.
#
# Runs as root on Arch with the build toolchain (the CI kernel build jobs).
# The packages are unpacked and tested in a disposable chroot.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PKG=$(dirname -- "$HERE")
die() { printf 'hardware-kernels verify: %s\n' "$*" >&2; exit 1; }

recipe=${1:?RECIPE}
shift
# The keyboard's modules before unlock, per recipe: the `initramfs` list of
# the hardware table's row for it.
case $recipe in
    linux-t2) MODULES=(t2bce_dma t2bce_core t2bce_vhci hid_apple) ;;
    linux-surface) MODULES=(8250_dw intel_lpss intel_lpss_pci pinctrl_icelake pinctrl_tigerlake surface_aggregator surface_aggregator_registry surface_aggregator_hub surface_hid_core surface_hid surface_kbd) ;;
    *) die "not a hardware kernel recipe: $recipe" ;;
esac
# shellcheck disable=SC2016
v=$(cd / && bash -c 'source "$1" >/dev/null; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$PKG/$recipe/PKGBUILD")
kernel='' headers=''
for f in "$@"; do
    case ${f##*/} in
        "$recipe-$v-x86_64.pkg.tar.zst") kernel=$f ;;
        "$recipe-headers-$v-x86_64.pkg.tar.zst") headers=$f ;;
        *) die "${f##*/} is not $recipe-$v or $recipe-headers-$v" ;;
    esac
done
[[ -n $kernel ]] || die "$recipe-$v-x86_64.pkg.tar.zst was not built"
[[ -n $headers ]] || die "$recipe-headers-$v-x86_64.pkg.tar.zst was not built"

((EUID == 0)) || die "run as root to set up the verifier chroot"
work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-verify.XXXXXX)
probe_user=''
cleanup() {
    if [[ -n $probe_user ]]; then
        pkill -KILL -u "$probe_user" 2>/dev/null || true
        userdel "$probe_user" || printf "hardware-kernels verify: could not remove %s\n" "$probe_user" >&2
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT

# Use a new account, separate from the builder. Only trusted installed tools
# enter the jail as programs until chroot has dropped privileges.
useradd --system --user-group --no-create-home --home-dir /work --shell /sbin/nologin "simurvan-probe-$$"
probe_user=simurvan-probe-$$
uid=$(id -u "$probe_user")
gid=$(id -g "$probe_user")
jail=$work/jail
install -d -m755 "$jail" "$jail/dev" "$jail/usr"
cp -a -- /bin /lib /lib64 /sbin "$jail/"
cp -a --reflink=auto -- /usr/{bin,include,lib,sbin,share} "$jail/usr/"
for dir in /usr/lib64 /usr/libexec; do
    [[ ! -e $dir ]] || cp -a --reflink=auto -- "$dir" "$jail/usr/"
done
mknod -m 666 "$jail/dev/null" c 1 3
install -d -m700 -o "$uid" -g "$gid" "$jail/work" "$jail/tmp"
install -m644 -- "$HERE/verify-contents.sh" "$jail/verify-contents.sh"
cp --reflink=auto -- "$kernel" "$jail/kernel.tar.zst"
cp --reflink=auto -- "$headers" "$jail/headers.tar.zst"
chmod 644 "$jail/"*.tar.zst

# No checkout or runner mounts. Clear the runner environment and prevent
# setuid executables and file capabilities from granting privileges.
env -i PATH=/usr/bin:/usr/sbin HOME=/work TMPDIR=/tmp LC_ALL=C \
    setpriv --no-new-privs -- chroot --userspec="+$uid:+$gid" --groups='' "$jail" \
    /usr/bin/bash /verify-contents.sh /work /kernel.tar.zst /headers.tar.zst "$recipe" "$v" "${MODULES[@]}" </dev/null
