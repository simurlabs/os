#!/usr/bin/env bash
# simurvan:lane arch
# A change to a channel lock (rc or stable, ADR 0374): the files it names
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
for ch in rc stable; do
    lock=packaging/channels/$ch.lock
    [ -f "$lock" ] || { echo "no $ch lock"; continue; }
    base=$work/base-$ch.lock
    if git show origin/main:"$lock" >"$base" 2>/dev/null && cmp -s "$base" "$lock"; then
        echo "ok   the $ch lock is unchanged"; continue
    fi
    locked=$work/locked-$ch
    mkdir -p "$locked"
    for f in $(bash packaging/channel-lock.sh files "$lock"); do
        for s in "" .sig; do curl -fsSL --retry 3 -o "$locked/$f$s" "$REPO_URL/candidates/$f$s"; done
    done
    [ -s "$base" ] || base=
    bash packaging/channel-lock.sh verify "$lock" "$locked" ${base:+"$base"}
    echo "ok   the $ch lock names what candidates serve"
done
