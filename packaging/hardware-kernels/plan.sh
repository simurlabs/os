#!/usr/bin/env bash
# Which hardware kernels a channel lacks at their recipes' versions (ADR
# 0068 decision 4): the Packages workflow builds only those, since a kernel
# build takes an hour or more and a rebuild is never the same bytes.
#
#   packaging/hardware-kernels/plan.sh CHANNEL [DB]
#
# Prints, for $GITHUB_OUTPUT, `build=<recipes>` (space separated, empty
# when every one is published) and `matrix=<the same as a JSON list>` (the
# build job's matrix), and one line per recipe on standard error saying
# which. DB is the channel's database file; without it, it is
# downloaded from REPO_URL (packaging/repo.conf). A database that cannot be
# read counts as empty: everything is built, which is the safe direction.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PKG=$(dirname -- "$HERE")
# shellcheck source=repo.conf
source "$PKG/repo.conf"
CHANNEL=${1:?CHANNEL}
db=${2:-}
RECIPES=(linux-t2 linux-surface)

work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-plan.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
if [[ -z $db ]]; then
    db=$work/db
    curl -fsSL --retry 3 -o "$db" "$REPO_URL/$CHANNEL/$REPO_NAME.db" 2>/dev/null || : >"$db"
fi
names=$work/names
: >"$names"
if [[ -s $db ]]; then
    tar -xzOf "$db" --wildcards '*/desc' 2>/dev/null | grep -E '\.pkg\.tar\.' >"$names" || :
fi

build=()
for r in "${RECIPES[@]}"; do
    # shellcheck disable=SC2016
    v=$(cd / && bash -c 'source "$1" >/dev/null; printf "%s-%s" "$pkgver" "$pkgrel"' _ "$PKG/$r/PKGBUILD")
    # Both packages of the recipe, or it is built again.
    if grep -qx "$r-$v-x86_64.pkg.tar.zst" "$names" && grep -qx "$r-headers-$v-x86_64.pkg.tar.zst" "$names"; then
        echo "$r $v is published in $CHANNEL; not rebuilt" >&2
    else
        echo "$r $v is not published in $CHANNEL: built" >&2
        build+=("$r")
    fi
done
printf 'build=%s\n' "${build[*]}"
json=''
for r in "${build[@]}"; do json+=${json:+,}\"$r\"; done
printf 'matrix=[%s]\n' "$json"
