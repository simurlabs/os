#!/usr/bin/env bash
# Package checks for verify.sh. In CI this runs inside the unprivileged chroot.
set -Eeuo pipefail
shopt -s inherit_errexit

die() { printf 'hardware-kernels verify: %s\n' "$*" >&2; exit 1; }

work=$1 kernel=$2 headers=$3 recipe=$4 v=$5
shift 5
MODULES=("$@")

mkdir -p "$work/root"
tar --zstd -xf "$kernel" -C "$work/root"
tar --zstd -xf "$headers" -C "$work/root"
rels=()
shopt -s dotglob
for dir in "$work/root/usr/lib/modules/"*; do
    [[ -d $dir && ! -L $dir ]] && rels+=("${dir##*/}")
done
shopt -u dotglob
((${#rels[@]} == 1)) || die "expected one kernel release, found: ${rels[*]:-none}"
rel=${rels[0]}
[[ $rel == *"${recipe#linux}" ]] || die "kernel release $rel does not end in ${recipe#linux}"
mods=$work/root/usr/lib/modules/$rel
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
mkdir -p "$work/mod"
cat >"$work/mod/simurvan_probe.c" <<'EOF'
#include <linux/module.h>
static int __init simurvan_probe_init(void) { return 0; }
static void __exit simurvan_probe_exit(void) {}
module_init(simurvan_probe_init);
module_exit(simurvan_probe_exit);
MODULE_LICENSE("GPL");
EOF
echo 'obj-m := simurvan_probe.o' >"$work/mod/Makefile"
make -C "$mods/build" M="$work/mod" modules >"$work/mod.log" 2>&1 ||
    { tail -n 40 "$work/mod.log" >&2; die "a module does not build against $recipe-headers"; }
magic=$(modinfo -F vermagic "$work/mod/simurvan_probe.ko")
[[ $magic == "$rel "* ]] || die "the module built against the headers is for '$magic', not $rel"
echo "$recipe-headers $v: a module builds against them (vermagic $rel)"
