#!/usr/bin/env bash
# The whole history of the checked-out commit, and nothing else.
#
#   packaging/fetch-history.sh [BRANCH...]   (in a checkout made with fetch-depth 1)
#
# simurvan's version counts the commits behind HEAD (rev-list --count), so
# the build needs all of them. `actions/checkout` with `fetch-depth: 0` also
# fetches every branch and tag, and this repository holds `e2e/*` branches
# of E2E logs and screens (1,882 of them, most of its 18 GB, on
# 2026-12-11), copied twice more by the builds. Packages (aarch64) ran out
# of disk on it ("No space left on device"). ISO E2E no longer pushes them
# (its logs are artifacts only, audit SH-1), but the old ones stay until
# they are deleted by hand. This fetches HEAD's own history only (15 MiB),
# the same count, and each BRANCH named (main, for a run that merges main
# into its commit) as origin/BRANCH: still the fast way once they are gone.
set -Eeuo pipefail

git config --global --add safe.directory "$PWD"
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
    git fetch --quiet --no-tags --unshallow origin "$(git rev-parse HEAD)"
fi
[[ $(git rev-parse --is-shallow-repository) == false ]] || {
    echo "fetch-history: the checkout is still shallow" >&2
    exit 1
}
for b in "$@"; do
    git fetch --quiet --no-tags origin "+refs/heads/$b:refs/remotes/origin/$b"
done
printf 'fetch-history: %s commits behind HEAD, .git is %s\n' \
    "$(git rev-list --count HEAD)" "$(du -sh .git | cut -f1)"
