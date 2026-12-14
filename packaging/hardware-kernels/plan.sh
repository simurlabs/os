#!/usr/bin/env bash
# Which hardware kernels a channel lacks at their recipes' versions (ADR
# 0068 decision 4): the Packages workflow builds only those, since a kernel
# build takes an hour or more and a rebuild is never the same bytes.
#
#   packaging/hardware-kernels/plan.sh [--would-build [--changed FILE]] CHANNEL [DB]
#
# Prints, for $GITHUB_OUTPUT, `build=<recipes>` (space separated, empty
# when every one is published) and `matrix=<the same as a JSON list>` (the
# build job's matrix), and one line per recipe on standard error saying
# which. DB is the channel's database file; without it, it is
# downloaded from REPO_URL (packaging/repo.conf): a channel with no
# database yet (404) has nothing published, so everything is built; any
# other failed download stops the plan, since building both kernels for a
# network error costs hours of runners per run (audit RX-CI-6). A file
# that is not a database counts as empty: everything is built.
#
# --would-build is the build-only workflow's (.github/workflows/
# hardware-kernels.yml): a recipe change is proven before it merges, so
# every recipe is built whatever CHANNEL has, and standard error still
# says what the publish would do. With --changed FILE (the paths a pull
# request changes, one per line), only the recipes those paths touch: a
# path under packaging/<recipe>/ is that recipe's; any other (kernel.sh,
# verify.sh, plan.sh, the keys, the workflow) is both's; an empty FILE is
# both's too.

set -Eeuo pipefail
shopt -s inherit_errexit

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PKG=$(dirname -- "$HERE")
# shellcheck source=../repo.conf
source "$PKG/repo.conf"
would=0 changed=''
while [[ ${1:-} == --* ]]; do
    case $1 in
        --would-build) would=1; shift ;;
        --changed) changed=${2:?--changed FILE}; shift 2 ;;
        *) echo "plan.sh: unknown option $1" >&2; exit 2 ;;
    esac
done
[[ -z $changed || $would == 1 ]] || { echo "plan.sh: --changed goes with --would-build" >&2; exit 2; }
[[ -z $changed || -r $changed ]] || { echo "plan.sh: cannot read $changed" >&2; exit 2; }
CHANNEL=${1:?CHANNEL}
db=${2:-}
RECIPES=(linux-t2 linux-surface)

# touched RECIPE: --changed names a path of RECIPE's, or a shared one, or
# nothing at all.
touched() {
    [[ -z $changed ]] && return 0
    local p any=0
    while IFS= read -r p; do
        [[ -n $p ]] || continue
        any=1
        case $p in
            packaging/"$1"/*) return 0 ;;
            packaging/linux-t2/* | packaging/linux-surface/*) ;;
            *) return 0 ;;
        esac
    done <"$changed"
    ((any == 0))
}

work=$(mktemp -d -p "${TMPDIR:-/var/tmp}" hk-plan.XXXXXX)
trap 'rm -rf -- "$work"' EXIT
if [[ -z $db ]]; then
    db=$work/db
    code=$(curl -sSL --retry 3 --retry-all-errors -o "$db" -w '%{http_code}' "$REPO_URL/$CHANNEL/$REPO_NAME.db") ||
        code=failed
    case $code in
        200) ;;
        404) : >"$db" ;;
        *) echo "plan.sh: cannot download the $CHANNEL database ($code); planning nothing rather than rebuilding every kernel" >&2; exit 1 ;;
    esac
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
        published=1
    else
        published=0
    fi
    if ((would == 0)); then
        if ((published)); then
            echo "$r $v is published in $CHANNEL; not rebuilt" >&2
        else
            echo "$r $v is not published in $CHANNEL: built" >&2
            build+=("$r")
        fi
        continue
    fi
    if ((published)); then pub="the publish would not rebuild it (published in $CHANNEL)"
    else pub="the publish would build it (not published in $CHANNEL)"; fi
    if touched "$r"; then
        echo "$r $v: built here to prove it, nothing published; $pub" >&2
        build+=("$r")
    else
        echo "$r $v: not touched by this change; not built; $pub" >&2
    fi
done
printf 'build=%s\n' "${build[*]}"
json=''
for r in "${build[@]}"; do json+=${json:+,}\"$r\"; done
printf 'matrix=[%s]\n' "$json"
