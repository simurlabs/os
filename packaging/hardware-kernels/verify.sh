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
# Runs on Arch with base-devel and Python 3.14+ (for zstd tar archives).
# The packages are unpacked separately under a scratch directory.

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

work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-verify.XXXXXX)
verifier=''
cleanup() {
    if [[ -n $verifier ]]; then
        pkill -KILL -u "$verifier" 2>/dev/null || true
        userdel "$verifier" || printf 'hardware-kernels verify: could not remove %s\n' "$verifier" >&2
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
mkdir -- "$work"/{kernel,headers,mod,tmp}
as_verifier=()
if ((EUID == 0)); then
    # Neither archive parsing nor the packaged Makefile needs root.
    useradd --system --no-create-home --home-dir "$work/tmp" --shell /bin/false "simurvan-verify-$$" ||
        die "cannot create the verification account"
    verifier=simurvan-verify-$$
    chmod 0711 "$work"
    chown "$verifier": "$work"/{kernel,headers,mod,tmp}
    as_verifier=(setpriv --reuid "$verifier" --regid "$(id -g "$verifier")" --clear-groups --no-new-privs --bounding-set=-all --)
fi
export HOME="$work/tmp" TMPDIR="$work/tmp"

extract() {
    # Keep relative links used by Kbuild, but reject links escaping this
    # archive's own tree and special files. Do not restore owners or setuid bits.
    # Open the input before dropping privileges so it can be private to the caller.
    "${as_verifier[@]}" python3 -I -c '
import sys, tarfile
with tarfile.open(fileobj=sys.stdin.buffer, mode="r:zst") as archive:
    archive.extractall(sys.argv[1], filter="data")
' "$2" <"$1" || die "cannot safely extract ${1##*/}"
}
extract "$kernel" "$work/kernel"
extract "$headers" "$work/headers"
mapfile -t rels < <(find "$work/kernel/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
((${#rels[@]} == 1)) || die "expected one kernel release, found: ${rels[*]:-none}"
rel=${rels[0]}
[[ $rel == *"${recipe#linux}" ]] || die "kernel release $rel does not end in ${recipe#linux}"
mods=$work/kernel/usr/lib/modules/$rel
[[ $(<"$mods/pkgbase") == "$recipe" ]] || die "$mods/pkgbase is not $recipe"
sig=$(dd if="$mods/vmlinuz" bs=1 skip=$((0x202)) count=4 status=none)
[[ $sig == HdrS ]] || die "the boot image has no x86 boot signature (HdrS at 0x202)"
missing=() builtin=0
for m in "${MODULES[@]}"; do
    # A module's file may spell its name with dashes or underscores.
    pat=${m//_/[_-]}
    if [[ -n $(find "$mods/kernel" -name "$pat.ko*" -print -quit) ]]; then
        continue
    fi
    # Built into the kernel: modules.builtin names it (kernel/…/NAME.ko),
    # and mkinitcpio has nothing to add for it.
    if [[ -f $mods/modules.builtin ]] && grep -Eq "/${pat}\.ko\$" "$mods/modules.builtin"; then
        builtin=$((builtin + 1))
        continue
    fi
    missing+=("$m")
done
((${#missing[@]} == 0)) || die "modules the keyboard needs before unlock are neither built nor built in: ${missing[*]}"
echo "$recipe $v: release $rel, pkgbase, boot signature, ${#MODULES[@]} keyboard modules ($builtin built in)"

# The headers build a module.
build=$work/headers/usr/lib/modules/$rel/build
[[ -d $build && ! -L $build ]] || die "$recipe-headers has no build directory for $rel"
cat >"$work/mod/simurvan_probe.c" <<'EOF'
#include <linux/module.h>
static int __init simurvan_probe_init(void) { return 0; }
static void __exit simurvan_probe_exit(void) {}
module_init(simurvan_probe_init);
module_exit(simurvan_probe_exit);
MODULE_LICENSE("GPL");
EOF
echo 'obj-m := simurvan_probe.o' >"$work/mod/Makefile"
if [[ -n $verifier ]]; then
    chown -- "$verifier": "$work/mod/"{Makefile,simurvan_probe.c}
fi
"${as_verifier[@]}" make -C "$build" M="$work/mod" modules </dev/null >"$work/mod.log" 2>&1 ||
    { tail -n 40 "$work/mod.log" >&2; die "a module does not build against $recipe-headers"; }
magic=$("${as_verifier[@]}" modinfo -F vermagic "$work/mod/simurvan_probe.ko")
[[ $magic == "$rel "* ]] || die "the module built against the headers is for '$magic', not $rel"
echo "$recipe-headers $v: a module builds against them (vermagic $rel)"
