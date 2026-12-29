#!/usr/bin/env bash
# Move a hardware kernel's pin (ADR 0068 decision 4): linux-t2 or
# linux-surface to another commit of its patch set, or onto another of
# Arch's linux releases. The only way the pin moves, and only in a pull
# request someone reviews and CI builds: the weekly snapshot move never
# touches it (packaging/move-snapshot.sh does not know these recipes).
#
#   packaging/bump-hardware-kernel.sh RECIPE COMMIT [--arch-linux VERSION-REL]
#
# RECIPE is linux-t2 or linux-surface; COMMIT a full commit id of its patch
# set's repository (the recipe's _patchset_url); --arch-linux moves the base
# to that release of Arch's linux (7.3.7.arch1-1), else it stays.
#
# It reads the commit itself (git, never a branch name), refuses one whose
# patch set says it is for another kernel than the base (t2linux's
# `version`, KVER=; linux-surface's patches/<series>/BASE), takes the files
# the recipe applies (t2linux: every top-level *.patch and extra_config;
# linux-surface: patches/<series>/*.patch and configs/surface-<series>.config),
# hashes each, hashes the base's sources (the kernel tarball by kernel.org's
# own sha256sums.asc and by download, Arch's patch and config by download),
# and writes the recipe's pin block: nothing outside it. pkgrel goes up by
# one when only the patch set moved, and back to 1 with a new base.
#
# For the tests: HK_UPSTREAM is a git URL or path used instead of
# _patchset_url, HK_FETCH a command run as `$HK_FETCH URL FILE` instead of
# curl, HK_NOW the time written as checked.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
die() { printf 'bump-hardware-kernel: %s\n' "$*" >&2; exit 1; }

recipe=${1:-} commit=${2:-}
shift 2 || die "usage: $0 linux-t2|linux-surface COMMIT [--arch-linux VERSION-REL]"
base_new=''
while (($#)); do
    case $1 in
        --arch-linux) base_new=${2:?--arch-linux VERSION-REL}; shift ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done
case $recipe in
    linux-t2 | linux-surface) ;;
    *) die "not a hardware kernel recipe: $recipe (linux-t2 or linux-surface)" ;;
esac
[[ $commit =~ ^[0-9a-f]{40}$ ]] || die "COMMIT must be a full commit id (40 hex digits), never a branch or tag: $commit"
[[ -z $base_new || $base_new =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?\.arch[0-9]+-[0-9]+$ ]] ||
    die "--arch-linux takes Arch's pkgver-pkgrel, like 7.3.7.arch1-1: $base_new"

pkgbuild=$HERE/$recipe/PKGBUILD
[[ -f $pkgbuild ]] || die "$pkgbuild is missing"
if ! grep -q '^# BEGIN pin' "$pkgbuild" || ! grep -q '^# END pin' "$pkgbuild"; then
    die "$pkgbuild has no pin block (# BEGIN pin … # END pin)"
fi
# What the recipe has now.
read_var() { # read_var NAME
    # shellcheck disable=SC2016
    bash -c 'startdir=$2; source "$1" >/dev/null; printf "%s" "${!3}"' _ "$pkgbuild" "$HERE/$recipe" "$1"
}
url=$(read_var _patchset_url)
base_old=$(read_var _arch_linux)
commit_old=$(read_var _patchset_commit)
pkgrel_old=$(read_var pkgrel)
base=${base_new:-$base_old}
pkgver=${base%-*}
kver=${pkgver%.arch*}
series=$(cut -d. -f1-2 <<<"$kver")
srctag=v${pkgver%.*}-${pkgver##*.}

fetch() { # fetch URL FILE
    if [[ -n ${HK_FETCH:-} ]]; then
        $HK_FETCH "$1" "$2"
    else
        curl -fsSL --retry 3 -o "$2" "$1"
    fi
}

work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-bump.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
git -C "$work" init -q up
git -C "$work/up" fetch -q --depth 1 "${HK_UPSTREAM:-$url}" "$commit" ||
    die "cannot fetch $commit from ${HK_UPSTREAM:-$url}"
show() { git -C "$work/up" show "$commit:$1"; }
date=$(git -C "$work/up" show -s --format=%ci "$commit")

paths=()
load_paths() {
    local -x LC_ALL=C
    local p
    git -C "$work/up" ls-tree -z --name-only "$@" | sort -z >"$work/paths"
    while IFS= read -r -d '' p; do
        [[ $p == *.patch ]] || continue
        # Recipes append these paths directly to raw download URLs.
        if [[ $p == *[!A-Za-z0-9._~/-]* || /$p/ == *//* || /$p/ == */./* || /$p/ == */../* ]]; then
            die "unsupported patch path at $commit: $(printf '%q' "$p")"
        fi
        paths+=("$p")
    done <"$work/paths"
}

# The patch set must say it is for this kernel.
case $recipe in
    linux-t2)
        said=$(show version | sed -n 's/^KVER=//p')
        [[ $said == "$kver" ]] ||
            die "t2linux's version at $commit says KVER=${said:-nothing}, not $kver: that commit is for another kernel"
        load_paths "$commit"
        fragment=extra_config
        ;;
    linux-surface)
        said=$(show "patches/$series/BASE" 2>/dev/null | tr -d '[:space:]') || said=''
        [[ $said == "v$kver" ]] ||
            die "linux-surface's patches/$series/BASE at $commit says ${said:-nothing}, not v$kver: that commit is for another kernel"
        load_paths -r "$commit" -- "patches/$series/"
        fragment=configs/surface-$series.config
        ;;
esac
((${#paths[@]})) || die "no patch at $commit"
show "$fragment" >/dev/null 2>&1 || die "$fragment is not at $commit"
sum_of() { show "$1" | sha256sum | cut -d' ' -f1; }

# The base: the kernel tarball's sum from kernel.org's signed list, and the
# same by download; Arch's patch and config by download.
major=${kver%%.*}
fetch "https://cdn.kernel.org/pub/linux/kernel/v$major.x/sha256sums.asc" "$work/sums.asc"
listed=$(awk -v f="linux-${pkgver%.*}.tar.xz" '$2 == f { print $1 }' "$work/sums.asc")
[[ $listed =~ ^[0-9a-f]{64}$ ]] || die "kernel.org's sha256sums.asc does not list linux-${pkgver%.*}.tar.xz"
fetch "https://cdn.kernel.org/pub/linux/kernel/v$major.x/linux-${pkgver%.*}.tar.xz" "$work/linux.tar.xz"
got=$(sha256sum "$work/linux.tar.xz" | cut -d' ' -f1)
[[ $got == "$listed" ]] || die "the kernel tarball downloaded is $got, kernel.org lists $listed"
fetch "https://github.com/archlinux/linux/releases/download/$srctag/linux-$srctag.patch.zst" "$work/arch.patch.zst"
fetch "https://gitlab.archlinux.org/archlinux/packaging/packages/linux/-/raw/$base/config.x86_64" "$work/config"
arch_patch=$(sha256sum "$work/arch.patch.zst" | cut -d' ' -f1)
config=$(sha256sum "$work/config" | cut -d' ' -f1)

now=${HK_NOW:-$(date '+%Y-%m-%d %H:%M %z')}
{
    echo '# BEGIN pin: written by packaging/bump-hardware-kernel.sh; moved only by a'
    echo '# reviewed pull request, never with the snapshot (ADR 0068 decision 4).'
    echo "_arch_linux=$base"
    echo "_patchset_url=$url"
    echo "_patchset_commit=$commit"
    echo "# The commit's date, and when the pin was read from upstream."
    echo "_patchset_date='$date'"
    echo "_patchset_checked='$now'"
    echo "# The kernel tarball, its signature, Arch's patch, its signature, Arch's"
    echo "# config.x86_64 (signatures are checked against validpgpkeys instead)."
    echo '_base_sums=('
    printf '\t%s\n' "$listed" SKIP "$arch_patch" SKIP "$config"
    echo ')'
    echo "# The patch set's files at the commit, in the order they are applied."
    echo '_patch_paths=('
    printf '\t%q\n' "${paths[@]}"
    echo ')'
    echo '_patch_sums=('
    for p in "${paths[@]}"; do printf '\t%s\n' "$(sum_of "$p")"; done
    echo ')'
    echo "_fragment_path=$fragment"
    echo "_fragment_sum=$(sum_of "$fragment")"
    echo '# END pin'
} >"$work/pin"

if [[ $base != "$base_old" ]]; then
    pkgrel=1
elif [[ $commit != "$commit_old" ]]; then
    pkgrel=$((pkgrel_old + 1))
else
    pkgrel=$pkgrel_old
fi
awk -v pin="$work/pin" -v pkgver="$pkgver" -v pkgrel="$pkgrel" '
    /^# BEGIN pin/ { while ((getline l < pin) > 0) print l; skip = 1; next }
    /^# END pin/ { skip = 0; next }
    skip { next }
    /^pkgver=/ { print "pkgver=" pkgver; next }
    /^pkgrel=/ { print "pkgrel=" pkgrel; next }
    { print }
' "$pkgbuild" >"$work/PKGBUILD"
cat -- "$work/PKGBUILD" >"$pkgbuild"
printf '%s: %s at %s (%d patches), on Arch linux %s, pkgrel %s\n' \
    "$recipe" "$url" "$commit" "${#paths[@]}" "$base" "$pkgrel"
echo "next: a pull request; CI builds the kernel from exactly these files"
