#!/usr/bin/env bash
# simurvan:lane arch
# A change to the stable lock (ADR 0374, 0383): the files it names
# are in candidates, unchanged, signed by the repository key, the simurvan
# package is the version the lock names, and no version goes back from
# that lock on main. A lock that is the same as main's is not checked.
set -eu
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
# safe.directory for this file's own git only (the command scope), never in
# ~/.gitconfig, which the files beside it in its part read too.
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0="$ROOT"
git fetch -q --depth=1 origin main
# shellcheck source=../packaging/repo.conf
. packaging/repo.conf
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
export GNUPGHOME=$work/gnupg
mkdir -m 0700 "$GNUPGHOME"
gpg --batch --import packaging/simurvan-keyring/simurvan.asc
# A release branch never changes the stable lock: main's moves on with each
# release, and the branch keeps the lock it was cut with, which is not a
# step back (ADR 0383). Only main and pull requests for it are checked.
# A pull request is judged by the branch it goes into (a release/* branch
# opened into main is checked like any other); a push by its own branch.
if [[ -n ${GITHUB_BASE_REF:-} ]]; then
    target=$GITHUB_BASE_REF
else
    target=${GITHUB_REF_NAME:-$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)}
fi
if [[ $target == release/* ]]; then
    echo "ok   $target is a release branch: the stable lock is main's"
    exit 0
fi
check_lock() {
    local ch=$1 lock base locked f s
    lock=packaging/channels/$ch.lock
    [ -f "$lock" ] || { echo "no $ch lock"; return 0; }
    base=$work/base-$ch.lock
    if git show origin/main:"$lock" >"$base" 2>/dev/null && cmp -s "$base" "$lock"; then
        echo "ok   the $ch lock is unchanged"; return 0
    fi
    locked=$work/locked-$ch
    mkdir -p "$locked"
    for f in $(bash packaging/channel-lock.sh files "$lock"); do
        for s in "" .sig; do curl -fsSL --retry 3 -o "$locked/$f$s" "$REPO_URL/candidates/$f$s"; done
    done
    [ -s "$base" ] || base=
    bash packaging/channel-lock.sh verify "$lock" "$locked" ${base:+"$base"}
    echo "ok   the $ch lock names what candidates serve"
}
check_lock stable
