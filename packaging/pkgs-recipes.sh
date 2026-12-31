#!/usr/bin/env bash
# The recipes repository at the commit packaging/repo.conf pins
# (PKGS_COMMIT, ADR 0388), checked out into DIR: its whole history without
# file contents, so a recipe's build time (its last commit) is the one the
# recipes repository's own CI uses. Every job that builds, checks or
# publishes its packages reads the recipes from here, never from a copy
# another job made.
#
#   packaging/pkgs-recipes.sh DIR      (prints DIR/pkgbuilds, absolute)
#
# PKGS_GIT_URL stands for https://github.com/$REPO_GITHUB in tests.
set -Eeuo pipefail
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=repo.conf
source "$HERE/repo.conf"
die() { printf 'pkgs-recipes: %s\n' "$*" >&2; exit 1; }
dir=${1:?DIR}
[[ $PKGS_COMMIT =~ ^[0-9a-f]{40}$ ]] || die "PKGS_COMMIT in repo.conf is not a full commit: ${PKGS_COMMIT:-unset}"
[[ ! -e $dir ]] || die "$dir is there already"
git clone -q --filter=blob:none --no-checkout "${PKGS_GIT_URL:-https://github.com/$REPO_GITHUB}" "$dir" ||
    die "cannot clone the recipes repository"
git -C "$dir" -c advice.detachedHead=false checkout -q "$PKGS_COMMIT" ||
    die "the recipes repository has no commit $PKGS_COMMIT"
[[ $(git -C "$dir" rev-parse HEAD) == "$PKGS_COMMIT" ]] || die "$dir is not at $PKGS_COMMIT"
[[ -d $dir/pkgbuilds ]] || die "the recipes repository at $PKGS_COMMIT has no pkgbuilds/"
(cd -- "$dir/pkgbuilds" && pwd)
