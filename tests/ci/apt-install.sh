#!/usr/bin/env bash
# Install a CI job's host tools from the runner's apt archive, and say why
# when the archive's index cannot provide them (audit FLAKE-5).
#
#   tests/ci/apt-install.sh [--attempts N] [--delay SECONDS] PACKAGE...
#
# ISO E2E job 148876704251 (run 48464793129, runner image
# 20261207.23.1): `apt-get update` fetched only packages.microsoft.com and
# exited 0, so the main archive's index was missing; `apt-get install`
# then failed with "Unable to locate package qemu-system-x86" and nothing
# said why. Here every PACKAGE must have an install candidate after the
# update (apt-cache policy) before anything is installed. When one has
# none, or the update itself fails, the configured sources and the index
# apt has are printed, and the update runs again after SECONDS * attempt;
# after N attempts it fails naming every package it could not find.
# Nothing is skipped and nothing else is installed instead.
#
# N is 1 to 5 (default 3), SECONDS 0 to 120 (default 15). Runs apt as root
# through sudo unless it already is root (the arm64 jobs' containers have no sudo).
# APT_INSTALL_ETC (default /etc/apt) is where the sources are read from for
# the diagnosis; tests point it at a stand-in.
set -uo pipefail

attempts=3 delay=15
while (($#)); do
    case $1 in
        --attempts) attempts=${2:-}; shift 2 ;;
        --delay) delay=${2:-}; shift 2 ;;
        --) shift; break ;;
        *) break ;;
    esac
done
die() { printf 'apt-install: %s\n' "$*" >&2; exit 2; }
[[ $attempts =~ ^[1-5]$ ]] || die "--attempts is 1 to 5, not '$attempts'"
if ! [[ $delay =~ ^[0-9]+$ ]] || ((delay > 120)); then die "--delay is 0 to 120 seconds, not '$delay'"; fi
(($#)) || die "no package named"
for p in "$@"; do
    [[ $p =~ ^[a-z0-9][a-z0-9+.:-]*$ ]] || die "'$p' is not a package name"
done
etc=${APT_INSTALL_ETC:-/etc/apt}
export LC_ALL=C

# as_root apt-get ARGS...: sudo resets the environment, so the frontend is
# set on apt-get's own command line.
as_root() {
    if ((EUID == 0)); then env DEBIAN_FRONTEND=noninteractive "$@"; else sudo DEBIAN_FRONTEND=noninteractive "$@"; fi
}

# missing PACKAGE...: prints the packages apt has no install candidate for
# (unknown to the index, or "Candidate: (none)").
missing() {
    local p cand
    for p in "$@"; do
        cand=$(apt-cache policy "$p" 2>/dev/null | awk '$1 == "Candidate:" { print $2; exit }')
        [[ -n $cand && $cand != "(none)" ]] || printf '%s\n' "$p"
    done
}

# sources: what apt was told to fetch, and what its index holds.
sources() {
    local f
    printf -- '--- apt sources (%s)\n' "$etc"
    for f in "$etc/sources.list" "$etc"/sources.list.d/*; do
        [[ -f $f ]] || continue
        printf -- '--- %s\n' "$f"
        cat -- "$f"
    done
    [[ -d $etc/sources.list.d ]] || printf -- '--- %s/sources.list.d does not exist\n' "$etc"
    printf -- '--- apt-cache policy (the index apt has)\n'
    apt-cache policy 2>&1
    printf -- '---\n'
}

for ((i = 1; ; i++)); do
    why=''
    if ! as_root apt-get -o Acquire::Retries=5 update; then
        why='apt-get update failed'
    else
        lost=$(missing "$@" | tr '\n' ' ')
        lost=${lost% }
        [[ -z $lost ]] || why="no install candidate for: $lost (the runner's package index lacks them)"
    fi
    if [[ -z $why ]]; then
        as_root apt-get -o Acquire::Retries=5 install -y --no-install-recommends "$@"
        exit
    fi
    sources
    if ((i >= attempts)); then
        printf '::error::apt-install: %s, after %s apt-get update attempts\n' "$why" "$i"
        exit 1
    fi
    printf '::warning::apt-install: attempt %s of %s: %s; apt-get update again in %s s\n' \
        "$i" "$attempts" "$why" "$((delay * i))"
    sleep "$((delay * i))"
done
