# shellcheck shell=bash
# The new system as one block image (ADR 0087, S1 of ADR 0086): the root
# file system an install will write to the disk as it is. Sourced by
# iso/build.sh, iso/make-image.sh and tests/root_image_test.sh. Needs mkfs.btrfs and
# btrfs from btrfs-progs 7.3 or later (SOURCE_DATE_EPOCH, DETERMINISTIC_SEED)
# and a C compiler (CC, or cc).
#
# root_image_shim WORK
#   compiles iso/reproducible/mkfs-seed.c to WORK/mkfs-seed.so and prints
#   its path: the clock and the random UUIDs mkfs.btrfs 7.3 still takes
#   for the subvolumes it makes, fixed for mkfs.btrfs alone.
#
# root_image_btrfs_progs
#   fails, saying so, unless mkfs.btrfs is from btrfs-progs 7.3 or later;
#   root_image_build checks it first.
#
# root_image_stage TREE STAGE INSTALLER ASIDE
#   lays the built root TREE out in STAGE as the install's btrfs is laid
#   out (INSTALLER --root-image-layout, crate::plan::SUBVOLUMES): TREE
#   becomes STAGE/@; what is under each other subvolume's mount point
#   moves to STAGE/<name>, and the mount point stays in @ as an empty
#   directory with its owner and mode (0755 root for one TREE did not
#   have, /.snapshots). /boot is the ESP's, not the image's: what is in it
#   moves to ASIDE and /boot stays empty. Renames only: TREE is gone
#   after, nothing is copied.
#
# root_image_build STAGE OUT INSTALLER PROFILE SHIM
#   writes STAGE to the file OUT with mkfs.btrfs exactly as INSTALLER
#   --root-image-mkfs says for PROFILE (release or fast, ADR 0037), SHIM
#   preloaded into it and nothing else.
#
# root_programs TREE TABLE
#   every program in TABLE (packaging/programs.tsv, ADR 0324) is in the
#   built root TREE, in /usr/bin, so nothing the desktop runs is missing
#   after an install without a network; prints each one that is not and
#   fails.
#
# root_image_check OUT INSTALLER
#   the image is a whole btrfs (btrfs check), labelled as step 4 labels
#   the one it makes, with one subvolume for each the install mounts.
#
# root_image_carry PROFILE ISO_BYTES IMAGE_BYTES [RELEASE_MARGIN_MIB]
#   whether the medium carries the block image, so step 7 writes it
#   (ADR 0088 decision 5): a fast ISO does when ISO_BYTES (what the ISO
#   holds without it) and IMAGE_BYTES stay under the fast ISO's 2900 MiB
#   (ADR 0037, its medium test's 3 GiB stick) by ROOT_IMAGE_MARGIN_MIB
#   (default 64: what xorriso adds). A release ISO (S1c, ADR 0089) does
#   when they also stay under 2048 MiB by RELEASE_MARGIN_MIB
#   (iso/driver-cache.conf's ISO_MARGIN_MIB): the bound ADR 0089 took from
#   GitHub's old 2 GiB per release file, kept for the block image alone
#   (ADR 0089 amended 2026-12-18; the ISO itself is held to an 8 GiB cap,
#   iso_size_check); without RELEASE_MARGIN_MIB never, as before S1c (ADR 0087
#   decision 5). With the image carried the live root stands on it (ADR
#   0089), so ISO_BYTES counts the live system's layer, not its whole root.
#   Prints the verdict with the sizes; returns 0 to carry it, 1 not to, 2
#   for a wrong call.
#
# root_image_used OUT
#   prints how many bytes of the image btrfs uses (its superblock's
#   bytes_used): the rest of the file is chunks mkfs.btrfs allocated and
#   left empty (ADR 0089 measures it on every build).
#
# root_image_measure OUT
#   prints one line, all in bytes: SIZE USED WRITTEN DATA METADATA SYSTEM
#   DUP: the file's size, what btrfs uses of it (bytes_used), what of the
#   file is written on the build's disk (its allocated blocks: the chunks
#   mkfs.btrfs allocated and left empty are holes there, zeros on an ISO,
#   ADR 0090), the bytes the data, metadata and system chunks take in it
#   (DUP counted twice), and how many chunks are DUP.
#
# root_image_guard SIZE USED RAW DUP [SFS]
#   fails loudly on a block image that regressed (ADR 0090), each in bytes
#   but DUP (a count): any DUP chunk (the image is single, step 7 makes
#   the installed metadata DUP); btrfs using more than 3/4 of RAW, the
#   files' own size (the data was not compressed); an image over 3/2 of
#   what btrfs uses plus 64 MiB, once it uses 512 MiB or more (mkfs.btrfs
#   7.3 allocates a new chunk when its groups are 70 % full, so up to 10/7
#   of what is used is expected, never more); and, given SFS (the live
#   root's airootfs.sfs, the same compression profile), an image over 3
#   times it. Prints why; returns 0 when none, 1 for a regression, 2 for a
#   wrong call.

# Check an absolute, normalized workspace path from the top down. A
# trusted sticky parent (such as /var/tmp) protects entries owned by
# the builder, but the workspace itself must not allow other writers.
root_image_work_check() {
    local dir=$1 ancestor=${2:-0} parent owner mode
    if [[ $dir != / ]]; then
        parent=${dir%/*}
        root_image_work_check "${parent:-/}" 1 || return 1
    fi
    # stat does not follow symlinks by default; check type, owner and
    # permissions from the same lookup.
    read -r owner mode < <(stat -c '%u %f' -- "$dir") || return 1
    mode=$((16#$mode))
    if [[ $owner != "$EUID" && ( $ancestor != 1 || $owner != 0 ) ]] ||
        (( (mode & 0170000) != 0040000 ||
           ((mode & 0022) && !(ancestor && (mode & 01000))) )); then
        printf 'root-image: unsafe workspace path component: %s\n' "$dir" >&2
        return 1
    fi
}

# The existing workspace can be cleared only after checking it and its
# ancestors. mkdir without -p fails if the name has been claimed since then.
root_image_work_create() {
    local dir=$1 parent=${1%/*}
    [[ $dir != / ]] || return 1
    root_image_work_check "${parent:-/}" 1 || return 1
    if [[ -e $dir || -L $dir ]]; then
        root_image_work_check "$dir" || return 1
        rm -rf -- "$dir" || return 1
    fi
    mkdir -m 700 -- "$dir"
}

root_image_shim() {
    local work=$1 here
    here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd) || return 1
    "${CC:-cc}" -shared -fPIC -O2 -Wall -Wextra -Werror \
        -o "$work/mkfs-seed.so" "$here/reproducible/mkfs-seed.c" || {
        printf 'root-image: cannot build %s\n' "$here/reproducible/mkfs-seed.c" >&2
        return 1
    }
    printf '%s\n' "$work/mkfs-seed.so"
}

root_image_stage() {
    local tree=$1 stage=$2 installer=$3 aside=$4 sv at layout
    [[ -d $tree/usr ]] || { printf 'root-image: no built root at "%s"\n' "$tree" >&2; return 1; }
    [[ ! -e $stage ]] || { printf 'root-image: "%s" is already there\n' "$stage" >&2; return 1; }
    layout=$("$installer" --root-image-layout) || return 1
    [[ $(head -n1 <<<"$layout") == '@ /' ]] || { printf 'root-image: the layout does not start with @ /: %s\n' "$layout" >&2; return 1; }
    mkdir -p -- "$stage" "$aside" || return 1
    mv -T -- "$tree" "$stage/@" || return 1
    while read -r sv at; do
        [[ $at == / ]] && continue
        [[ $sv == @* && $at == /* && $at != */../* ]] || { printf 'root-image: a strange subvolume line: %s %s\n' "$sv" "$at" >&2; return 1; }
        if [[ -d $stage/@$at ]]; then
            mv -T -- "$stage/@$at" "$stage/$sv" || return 1
            install -d -- "$stage/@$at" || return 1
            chmod --reference="$stage/$sv" -- "$stage/@$at" || return 1
            chown --reference="$stage/$sv" -- "$stage/@$at" || return 1
        else
            install -d -m 0755 -- "$stage/$sv" "$stage/@$at" || return 1
        fi
    done <<<"$layout"
    if [[ -d $stage/@/boot ]]; then
        find "$stage/@/boot" -mindepth 1 -maxdepth 1 -exec mv -t "$aside" -- {} + || return 1
    else
        install -d -m 0755 -- "$stage/@/boot" || return 1
    fi
}

# root_image_btrfs_progs: mkfs.btrfs is from btrfs-progs 7.3 or later.
# An older one ignores SOURCE_DATE_EPOCH and DETERMINISTIC_SEED and makes an
# image that differs on every build, which nothing else would notice until
# two builds were compared.
root_image_btrfs_progs() {
    local v major minor
    v=$(mkfs.btrfs --version 2>/dev/null | sed -n 's/.*btrfs-progs v\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2/p' | head -n1)
    read -r major minor <<<"$v"
    if [[ -z ${major:-} ]] || ((major < 7 || (major == 7 && minor < 3))); then
        v=${major:+$major.$minor}
        printf 'root-image: mkfs.btrfs is from btrfs-progs %s; 7.3 or later is needed for an image that is the same on every build\n' \
            "${v:-of an unknown version}" >&2
        return 1
    fi
}

root_image_build() {
    local stage=$1 out=$2 installer=$3 profile=$4 shim=$5 kind value
    local -a env=() args=()
    [[ -f $shim ]] || { printf 'root-image: no %s\n' "$shim" >&2; return 1; }
    root_image_btrfs_progs || return 1
    while IFS=' ' read -r kind value; do
        case $kind in
            env) env+=("$value") ;;
            arg) args+=("$value") ;;
            *) printf 'root-image: the installer said "%s %s"\n' "$kind" "$value" >&2; return 1 ;;
        esac
    done < <("$installer" --root-image-mkfs "$stage" "$out" "$profile" || echo "fail")
    ((${#env[@]} == 3 && ${#args[@]} > 10)) || { printf 'root-image: no mkfs.btrfs call for %s\n' "$stage" >&2; return 1; }
    rm -f -- "$out" || return 1
    : >"$out" || return 1
    env "${env[@]}" LD_PRELOAD="$shim" mkfs.btrfs "${args[@]}"
}

root_image_check() {
    local out=$1 installer=$2 sv at label refs
    btrfs check --readonly -- "$out" >/dev/null 2>&1 || {
        printf 'root-image: btrfs check finds %s damaged\n' "$out" >&2
        return 1
    }
    label=$(btrfs inspect-internal dump-super -- "$out" | awk -F'\t+' '$1 == "label" {print $2}')
    [[ $label == simurvan ]] || { printf 'root-image: %s is labelled "%s", not simurvan\n' "$out" "$label" >&2; return 1; }
    refs=$(btrfs inspect-internal dump-tree -t root -- "$out" | sed -n 's/^[[:space:]]*root ref key dirid 256 sequence [0-9]* name \(.*\)$/\1/p' | LC_ALL=C sort)
    while read -r sv at; do
        grep -qxF -- "$sv" <<<"$refs" || { printf 'root-image: %s has no subvolume %s (for %s)\n' "$out" "$sv" "$at" >&2; return 1; }
    done < <("$installer" --root-image-layout)
}

root_image_carry() {
    local profile=${1:-} iso=${2:-} img=${3:-} relmargin=${4:-} margin=${ROOT_IMAGE_MARGIN_MIB:-64}
    local limit=$((2900 << 20)) total
    [[ $iso =~ ^[0-9]+$ && $img =~ ^[0-9]+$ && $margin =~ ^[0-9]+$ ]] ||
        { printf 'root-image: carry wants sizes in bytes, not "%s" "%s" (margin "%s")\n' "$iso" "$img" "$margin" >&2; return 2; }
    [[ -z $relmargin || $relmargin =~ ^[0-9]+$ ]] ||
        { printf 'root-image: the release margin is MiB, not "%s"\n' "$relmargin" >&2; return 2; }
    total=$((iso + img + (margin << 20)))
    case $profile in
        fast)
            if ((total < limit)); then
                printf 'the block image (%s MiB) goes on the medium: the fast ISO comes to about %s MiB with it, under its 2900 MiB limit\n' \
                    "$((img >> 20))" "$((total >> 20))"
                return 0
            fi
            printf 'the block image (%s MiB) stays off the medium: the fast ISO would come to about %s MiB with it, over its 2900 MiB limit (ADR 0037); installs from it copy files (ADR 0088)\n' \
                "$((img >> 20))" "$((total >> 20))"
            return 1
            ;;
        release)
            if [[ -z $relmargin ]]; then
                printf 'the block image (%s MiB) stays off the release medium until S1c (ADR 0087 decision 5)\n' "$((img >> 20))"
                return 1
            fi
            limit=$(((2048 - relmargin) << 20))
            if ((relmargin < 2048 && total < limit)); then
                printf "the block image (%s MiB) goes on the release medium: the ISO comes to about %s MiB with it, under its release bound (2048 MiB less the %s MiB margin, ADR 0089)\n" \
                    "$((img >> 20))" "$((total >> 20))" "$relmargin"
                return 0
            fi
            printf "the block image (%s MiB) stays off the release medium: the ISO would come to about %s MiB with it, over %s MiB (its release bound, 2048 MiB less the %s MiB margin, ADR 0089); installs from it copy files (ADR 0088)\n" \
                "$((img >> 20))" "$((total >> 20))" "$((2048 - relmargin))" "$relmargin"
            return 1
            ;;
        *)
            printf 'root-image: unknown profile "%s"\n' "$profile" >&2
            return 2
            ;;
    esac
}

root_image_used() {
    local out=$1 used
    used=$(btrfs inspect-internal dump-super -- "$out" 2>/dev/null | awk '$1 == "bytes_used" && !n++ { print $2 }') || used=''
    [[ $used =~ ^[0-9]+$ ]] || { printf 'root-image: cannot read bytes_used of %s\n' "$out" >&2; return 1; }
    printf '%s\n' "$used"
}

root_image_measure() {
    local out=$1 size used written chunks
    size=$(stat -c %s -- "$out" 2>/dev/null) || size=''
    used=$(root_image_used "$out") || return 1
    written=$(du --block-size=1 -- "$out" 2>/dev/null | cut -f1) || written=''
    # The chunk tree: each chunk's length and type, then its stripe count.
    chunks=$(btrfs inspect-internal dump-tree -t chunk -- "$out" 2>/dev/null | awk '
        $1 == "length" && $7 == "type" { len = $2; type = $8; next }
        $1 == "num_stripes" && type != "" {
            b = len * $2
            if (type ~ /^DATA/) d += b; else if (type ~ /^METADATA/) m += b; else if (type ~ /^SYSTEM/) s += b
            if (type ~ /DUP/) dup++
            n++; type = ""
        }
        END { if (n) printf "%.0f %.0f %.0f %.0f\n", d, m, s, dup }') || chunks=''
    [[ $size =~ ^[0-9]+$ && $written =~ ^[0-9]+$ && $chunks =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]] || {
        printf 'root-image: cannot measure %s (size "%s", written "%s", chunks "%s")\n' "$out" "$size" "$written" "$chunks" >&2
        return 1
    }
    printf '%s %s %s %s\n' "$size" "$used" "$written" "$chunks"
}

root_image_guard() {
    local size=${1:-} used=${2:-} raw=${3:-} dup=${4:-} sfs=${5:-} v bad=0
    for v in "$size" "$used" "$raw" "$dup"; do
        [[ $v =~ ^[0-9]+$ ]] || { printf 'root-image: the guard wants numbers, not "%s" "%s" "%s" "%s"\n' "$size" "$used" "$raw" "$dup" >&2; return 2; }
    done
    [[ -z $sfs || $sfs =~ ^[0-9]+$ ]] || { printf 'root-image: the live root size is not a number: "%s"\n' "$sfs" >&2; return 2; }
    if ((dup > 0)); then
        printf 'root-image: the block image has %s DUP chunks: it is written single (ADR 0090)\n' "$dup" >&2
        bad=1
    fi
    if ((used * 4 > raw * 3)); then
        printf 'root-image: btrfs uses %s MiB of the block image for %s MiB of files: its data is not compressed (ADR 0090)\n' \
            "$((used >> 20))" "$((raw >> 20))" >&2
        bad=1
    fi
    if ((used >= (512 << 20) && size * 2 > used * 3 + (64 << 20) * 2)); then
        printf 'root-image: the block image is %s MiB for %s MiB btrfs uses: more empty chunks than mkfs.btrfs leaves (ADR 0090)\n' \
            "$((size >> 20))" "$((used >> 20))" >&2
        bad=1
    fi
    # Never larger than the files it holds plus btrfs's own fixed part, the
    # same 64 MiB the empty-chunk rule allows (ADR 0233; a small image is
    # mostly that part). It was bounded by 3 times the live root, which
    # stopped tracking it once the system carried apps the live root does
    # not; SFS is still checked a number.
    if ((size > raw + (64 << 20))); then
        printf 'root-image: the block image is %s MiB, larger than the %s MiB of files it holds and 64 MiB (ADR 0233)\n' \
            "$((size >> 20))" "$((raw >> 20))" >&2
        bad=1
    fi
    return "$bad"
}

# root_executable TREE PATH: PATH is an executable file of the built root
# TREE, every link on its way followed inside TREE (ADR 0343). A link's
# absolute target is a path of the built root, never of the machine
# building it: Quickshell installs /usr/bin/qs -> /usr/bin/quickshell,
# which a test of "$tree/usr/bin/qs" read on the build container, where no
# quickshell is. Each part of the path is read in turn, so a linked folder
# (/bin -> usr/bin) is followed the same way, ".." never leaves the root,
# and at most 40 links are followed in all, as the kernel allows, so any
# loop, of files or of folders, ends (review on #402).
root_executable() {
    local tree=$1 rest=${2#/} done="" part target hops=0 more
    while [[ -n $rest ]]; do
        part=${rest%%/*} more=""
        if [[ $rest == */* ]]; then rest=${rest#*/} more=1; else rest=""; fi
        case $part in
        "" | .) continue ;;
        ..)
            done=${done%/*}
            continue
            ;;
        esac
        if [[ -L $tree$done/$part ]]; then
            ((++hops > 40)) && return 1
            # Every byte of the target: $( ) drops trailing newlines, so a
            # dot rides after it and readlink's own newline is all that is
            # cut (review on #402).
            target=$(
                readlink -- "$tree$done/$part" || exit 1
                printf .
            ) || return 1
            target=${target%.}
            target=${target%$'\n'}
            [[ $target == /* ]] && done=""
            target=${target#/}
            # A slash after the link still asks for a folder.
            rest=$target${more:+/}$rest
        else
            # Every part with a slash after it is a folder that is there,
            # as the kernel asks: missing/../x and file/ do not resolve
            # (review on #402).
            if [[ -n $more && ! -d $tree$done/$part ]]; then
                return 1
            fi
            done=$done/$part
            [[ -n $more ]] && [[ -z $rest ]] && return 1
        fi
    done
    [[ -n $done && -f $tree$done && -x $tree$done ]]
}

root_programs() {
    local tree=$1 table=$2 prog pkg by missing=0
    [[ -d $tree/usr/bin ]] || { printf 'root-programs: no %s/usr/bin\n' "$tree" >&2; return 1; }
    [[ -f $table ]] || { printf 'root-programs: no %s\n' "$table" >&2; return 1; }
    while IFS=$'\t' read -r prog pkg by; do
        [[ -z $prog || $prog == \#* ]] && continue
        if ! root_executable "$tree" "/usr/bin/$prog"; then
            printf 'root-programs: %s (from %s, through %s) is not in the built root\n' "$prog" "$pkg" "$by" >&2
            missing=$((missing + 1))
        fi
    done <"$table"
    ((missing == 0))
}
