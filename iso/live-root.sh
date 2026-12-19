# shellcheck shell=bash
# The live system booted from the system's own block image (ADR 0089, S1c
# of ADR 0086). Sourced by iso/make-image.sh, iso/build.sh and
# tests/adr_0089_test.sh.
#
# When the medium carries the block image (simurvan/image/root.btrfs, ADR
# 0088), the live root is not a second copy of the system: the live
# initramfs (hooks/simurvan-medium) mounts root.btrfs read-only (its root
# subvolume, @) and puts the live system's own layer over it, the medium's
# arch/x86_64/airootfs.sfs, with a tmpfs over both (overlayfs). The layer
# holds only what the live system has that the image does not show as it
# is (the installer, the live units, live-identity, netcheck, releng's
# tools, every file that differs) and a whiteout for each path of the image
# the live system does not have: the live root is exactly the one mkarchiso
# built. The marker LIVE_LAYER_MARK says so on the medium, and names the
# image and its subvolume; without it airootfs.sfs is the whole live root,
# as before.
#
# live_layer_build LIVE IMAGE_ROOT WORK OUT
#   writes the layer of LIVE over IMAGE_ROOT (STAGE/@) to the squashfs OUT,
#   compressed as SFS_OPTS (iso/compression.sh) says, as mkarchiso writes
#   airootfs.sfs; WORK/live-layer/ keeps iso/live-layer.py's lists
#   (from-image.list: the paths read from the image). Prints the counts.
#
# live_layer_mark TREE
#   writes TREE/LIVE_LAYER_MARK: the image and the subvolume the live root
#   stands on.
#
# live_layer_swap TREE LAYER
#   puts LAYER on the medium as the live root image (TREE/arch/x86_64/
#   airootfs.sfs, and archiso's airootfs.sha512 for it) and marks it.
#
# live_cat LAYER_OR_SFS A FROM_IMAGE PATH
#   prints PATH of the live root the medium makes: from the squashfs when it
#   holds it, else, when FROM_IMAGE lists it (a layered medium), from A, the
#   live root mkarchiso built, whose copy of it the image holds byte for
#   byte (iso/live-layer.py compared them). For iso/build.sh's checks.
#
# live_lls SFS A FROM_IMAGE PATH
#   the same for `unsquashfs -lls`'s line of PATH (mode, owner), from A as
#   ls -ld prints it when it is read from the image.

# shellcheck disable=SC2034  # read by the scripts that source this file
LIVE_LAYER_MARK=arch/x86_64/airootfs.layer
LIVE_LAYER_IMAGE=simurvan/image/root.btrfs
LIVE_LAYER_SUBVOL=@

live_layer_build() {
    local live=$1 image=$2 work=$3 out=$4 here lists
    here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || return 1
    lists=$work/live-layer
    rm -rf -- "$lists" "$out" || return 1
    python3 "$here/live-layer.py" "$live" "$image" "$lists" || return 1
    [[ -f $lists/exclude.list && -f $lists/whiteout.pseudo ]] || return 1
    ((${#SFS_OPTS[@]})) || { printf 'live-root: no SFS_OPTS (source iso/compression.sh first)\n' >&2; return 1; }
    mksquashfs "$live" "$out" -noappend -no-progress -quiet -wildcards \
        -ef "$lists/exclude.list" -pf "$lists/whiteout.pseudo" "${SFS_OPTS[@]}" >"$work/live-layer.log" 2>&1 || {
        tail -n 20 "$work/live-layer.log" >&2
        return 1
    }
}

live_layer_mark() {
    local tree=$1
    install -d -- "$tree/${LIVE_LAYER_MARK%/*}" || return 1
    printf '%s %s\n' "$LIVE_LAYER_IMAGE" "$LIVE_LAYER_SUBVOL" >"$tree/$LIVE_LAYER_MARK"
}

live_layer_swap() {
    local tree=$1 layer=$2 dir
    dir=$tree/arch/x86_64
    [[ -f $dir/airootfs.sfs && -s $layer ]] || { printf 'live-root: no %s or no layer %s\n' "$dir/airootfs.sfs" "$layer" >&2; return 1; }
    [[ -f $tree/$LIVE_LAYER_IMAGE ]] || { printf 'live-root: the medium carries no %s to stand on\n' "$LIVE_LAYER_IMAGE" >&2; return 1; }
    # A signed airootfs.sfs (mkarchiso -g, -c) would no longer match.
    if compgen -G "$dir/airootfs.sfs.*sig" >/dev/null; then
        printf 'live-root: %s is signed by mkarchiso; the layer would not match it\n' "$dir/airootfs.sfs" >&2
        return 1
    fi
    install -m644 -- "$layer" "$dir/airootfs.sfs" || return 1
    if [[ -f $dir/airootfs.sha512 ]]; then
        (cd -- "$dir" && sha512sum airootfs.sfs >airootfs.sha512) || return 1
    fi
    live_layer_mark "$tree"
}

live_cat() {
    local sfs=$1 a=$2 from=$3 path=$4
    if unsquashfs -cat "$sfs" "$path" 2>/dev/null; then
        return 0
    fi
    [[ -s $from ]] && grep -qxF -- "$path" "$from" || return 1
    cat -- "$a/$path"
}

live_lls() {
    local sfs=$1 a=$2 from=$3 path=$4 line
    # A symlink's line ends in " -> TARGET" (usr/bin/python3): cut it, so
    # every caller matches the path at the end of the line alike.
    line=$(unsquashfs -lls "$sfs" "$path" 2>/dev/null | sed -E 's/ -> .*$//' | grep -E " squashfs-root/$path\$") || line=''
    if [[ -n $line ]]; then
        printf '%s\n' "$line"
        return 0
    fi
    [[ -s $from ]] && grep -qxF -- "$path" "$from" || return 1
    # The same columns unsquashfs -lls starts with: the mode string.
    printf '%s %s squashfs-root/%s\n' "$(stat -c '%A' -- "$a/$path")" "$(stat -c '%U/%G %s' -- "$a/$path")" "$path"
}
