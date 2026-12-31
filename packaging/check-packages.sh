#!/usr/bin/env bash
# What a publish may add to a channel, read from each package itself before
# a key signs it (audit RV-CI-1):
#
#   packaging/check-packages.sh CHANNEL PACKAGE...
#
# - the file's name is PKGNAME-PKGVER-ARCH.pkg.tar.* of its own .PKGINFO,
#   and every .PKGINFO field is a supported makepkg `key = value`:
#   repo-add names the database entry by .PKGINFO, so every check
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
# names from instead of packaging/ (tests/publish_github_test.sh).
# PKGS_RECIPES, when set, is the pinned recipes repository's pkgbuilds/
# (PKGS_COMMIT of repo.conf, ADR 0388): the names its recipes build are
# allowed too, on testing and rc, never on a -nonfree channel. Needs
# bsdtar with zstd, and what check-keyring-package.sh needs for
# a keyring.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
# shellcheck source=pkginfo.sh
source "$HERE/pkginfo.sh"
die() { printf 'check-packages: %s\n' "$*" >&2; exit 1; }

CHANNEL=${1:?CHANNEL}
shift
(($#)) || die "no packages given"
RECIPES=${PUBLISH_RECIPES:-$HERE}
# The recipes are read from / (cd /, so no file beside the caller is
# sourced): a relative folder must be made absolute first.
RECIPES=$(cd -- "$RECIPES" && pwd) || die "no recipes folder $RECIPES"
if [[ -n ${PKGS_RECIPES:-} ]]; then
    PKGS_RECIPES=$(cd -- "$PKGS_RECIPES" && pwd) || die "no recipes folder $PKGS_RECIPES"
fi
recipe_names() { # recipe_names DIR: every pkgname of DIR/*/PKGBUILD
    local r n
    for r in "$1"/*/PKGBUILD; do
        [[ -f $r ]] || die "no recipes under $1"
        # shellcheck disable=SC2016
        n=$(cd / && bash -c 'source "$1" >/dev/null; printf "%s\n" "${pkgname[@]}"' _ "$r") ||
            die "cannot read the pkgname of $r"
        printf '%s\n' "$n"
    done
}
names=$(recipe_names "$RECIPES")
what="this checkout's recipes build (packaging/*/PKGBUILD)"
if [[ -n ${PKGS_RECIPES:-} ]]; then
    names+=$'\n'$(recipe_names "$PKGS_RECIPES")
    what="this checkout's recipes or the pinned recipes repository's build (packaging/*/PKGBUILD, PKGS_COMMIT)"
fi
allowed=$names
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
    info=$(read_pkginfo "$p")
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
