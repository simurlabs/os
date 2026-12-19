#!/usr/bin/env bash
# What a publish may add to a channel, read from each package itself before
# a key signs it (audit RV-CI-1):
#
#   packaging/check-packages.sh CHANNEL PACKAGE...
#
# - the file's name is PKGNAME-PKGVER-ARCH.pkg.tar.* of its own .PKGINFO,
#   and every line of that .PKGINFO is makepkg's `key = value` (or a
#   comment): repo-add names the database entry by .PKGINFO, so every check
#   that goes by the file name (this one, the nonfree split, the keyring
#   check, the hardware kernels' verify.sh) holds for the name installs see;
# - PKGNAME is one this checkout's recipes build (pkgname of
#   packaging/*/PKGBUILD), and on a -nonfree channel one of
#   NONFREE_PACKAGES;
# - every simurvan-keyring is this checkout's (check-keyring-package.sh),
#   unless this publish signs none of it: candidates (exact files with
#   their own signatures) and KEEP_SIGS=1 with its .sig beside it
#   (promotion, the keyring signed when it went to testing).
#
# packaging/publish-github.sh runs it on every package it is given, and the
# publish jobs run it before the signing key is imported, as the build
# that made the packages ran upstream code as an account that could add
# files to out/. PUBLISH_RECIPES is a directory of recipes to take the
# names from instead of packaging/ (tests/publish_github_test.sh). Needs
# bsdtar or GNU tar with zstd, and what check-keyring-package.sh needs for
# a keyring.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'check-packages: %s\n' "$*" >&2; exit 1; }

CHANNEL=${1:?CHANNEL}
shift
(($#)) || die "no packages given"
RECIPES=${PUBLISH_RECIPES:-$HERE}
names=''
for r in "$RECIPES"/*/PKGBUILD; do
    [[ -f $r ]] || die "no recipes under $RECIPES"
    # shellcheck disable=SC2016
    n=$(cd / && bash -c 'source "$1" >/dev/null; printf "%s\n" "${pkgname[@]}"' _ "$r") ||
        die "cannot read the pkgname of $r"
    names+=$n$'\n'
done
allowed=$names what="this checkout's recipes build (packaging/*/PKGBUILD)"
if [[ $CHANNEL == *"$NONFREE_SUFFIX" ]]; then
    allowed=$(tr ' ' '\n' <<<"$NONFREE_PACKAGES") what="of NONFREE_PACKAGES ($NONFREE_PACKAGES)"
fi
field() { # field KEY: the value of the one line KEY = VALUE of $info ($b's .PKGINFO)
    local v
    v=$(awk -v k="$1" 'index($0, k " = ") == 1 { print substr($0, length(k) + 4) }' <<<"$info")
    [[ $v =~ ^[^[:space:]]+$ ]] || die "$b: its .PKGINFO has no single $1 (${v:-none})"
    printf '%s' "$v"
}

for p in "$@"; do
    b=$(basename -- "$p")
    [[ -f $p && ! -L $p ]] || die "$b: not a package file"
    info=$(bsdtar -xOf "$p" .PKGINFO 2>/dev/null || tar -xOf "$p" .PKGINFO 2>/dev/null) || die "$b: no .PKGINFO"
    # repo-add reads each line as `IFS=' =' read -r key value` and keeps the
    # last value of a key (libalpm trims too): take only makepkg's own
    # "key = value" form, so both read every line alike (audit RV-CI-1).
    if odd=$(grep -nvE '^(#.*|[a-z0-9_]+ = .*)?$' <<<"$info"); then
        die "$b: its .PKGINFO has a line repo-add would read otherwise: ${odd%%$'\n'*}"
    fi
    n=$(field pkgname)
    v=$(field pkgver)
    a=$(field arch)
    [[ ${b:0:${#n}+${#v}+${#a}+2} == "$n-$v-$a" && ${b:${#n}+${#v}+${#a}+2} =~ ^\.pkg\.tar(\.[A-Za-z0-9]+)?$ ]] ||
        die "$b: its .PKGINFO says $n $v $a, so its name is $n-$v-$a.pkg.tar.*: the database would list it as $n"
    grep -qxF -- "$n" <<<"$allowed" ||
        die "$b: $n is not a package $what; refusing to sign or publish it in $CHANNEL"
    if [[ $n == simurvan-keyring && $CHANNEL != candidates ]] && ! [[ ${KEEP_SIGS:-} == 1 && -f $p.sig ]]; then
        "$HERE/check-keyring-package.sh" "$p" >/dev/null ||
            die "$b: a simurvan-keyring that is not this checkout's; refusing to sign it"
    fi
done
printf 'check-packages: %d package(s) for %s are what their names say and this checkout builds\n' "$#" "$CHANNEL"
