#!/usr/bin/env bash
# commit-published.sh DB SHA: is [simurvan]'s package of commit SHA in the
# pacman database DB already (ADR 0303)? Its version names the commit
# (packaging/simurvan/PKGBUILD: <version>.r<count>.g<8 hex>), so a second
# run for the same commit (a manual dispatch beside the one CI started) has
# nothing new to publish; its rebuild would be other bytes under the same
# name, which publish-github.sh rightly refuses.
# Prints the published file and exits 0 when it is there, 1 when it is not,
# 2 when DB cannot be read or SHA is not a commit id.
set -uo pipefail
[[ $# -eq 2 ]] || { echo "usage: commit-published.sh DB SHA" >&2; exit 2; }
db=$1 sha=$2
[[ $sha =~ ^[0-9a-f]{8,40}$ ]] || { echo "commit-published: not a commit id: '$sha'" >&2; exit 2; }
[[ -r $db ]] || { echo "commit-published: cannot read $db" >&2; exit 2; }
files=$(tar -xzOf "$db" --wildcards '*/desc' 2>/dev/null | awk '/^%FILENAME%$/ { getline; print }') ||
    { echo "commit-published: $db is not a pacman database" >&2; exit 2; }
hit=$(grep -E "^simurvan-[0-9][0-9a-z.]*\.r[1-9][0-9]*\.g${sha:0:8}-[1-9][0-9]*-x86_64\.pkg\.tar\.zst$" <<<"$files" | head -n1)
[[ -n $hit ]] || exit 1
printf '%s\n' "$hit"
