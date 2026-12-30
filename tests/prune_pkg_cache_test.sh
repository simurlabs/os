#!/usr/bin/env bash
# simurvan:lane arch
# packaging/prune-pkg-cache.sh keeps the newest version of each package
# (by pacman's vercmp), per architecture, with its signature, and drops
# orphaned signatures. Needs vercmp (pacman).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
pass=0 fail=0
check() {
    local what=$1
    shift
    if "$@"; then pass=$((pass + 1)); else echo "FAIL: $what"; fail=$((fail + 1)); fi
}
command -v vercmp >/dev/null || { echo "SKIP: no vercmp (needs pacman)"; exit 0; }

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
for f in \
    linux-6.17.1.arch1-1-x86_64.pkg.tar.zst \
    linux-6.17.10.arch1-1-x86_64.pkg.tar.zst \
    linux-6.17.9.arch1-2-x86_64.pkg.tar.zst \
    linux-firmware-intel-20260101-1-any.pkg.tar.zst \
    linux-firmware-intel-20251201-1-any.pkg.tar.zst \
    python-3.14.10-1-x86_64.pkg.tar.zst \
    python-1:3.13.0-1-x86_64.pkg.tar.zst \
    tzdata-2026a-1-x86_64.pkg.tar.zst \
    tzdata-2026a-2-x86_64.pkg.tar.zst \
    old-1-1-any.pkg.tar.xz; do
    : >"$d/$f"
    : >"$d/$f.sig"
done
: >"$d/gone-1-1-any.pkg.tar.zst.sig"

listing() { find "$d" -mindepth 1 -printf '%f\n' | LC_ALL=C sort | tr '\n' ' '; }
bash "$ROOT/packaging/prune-pkg-cache.sh" "$d" >/dev/null
left=$(listing)
want="linux-6.17.10.arch1-1-x86_64.pkg.tar.zst linux-6.17.10.arch1-1-x86_64.pkg.tar.zst.sig linux-firmware-intel-20260101-1-any.pkg.tar.zst linux-firmware-intel-20260101-1-any.pkg.tar.zst.sig old-1-1-any.pkg.tar.xz old-1-1-any.pkg.tar.xz.sig python-1:3.13.0-1-x86_64.pkg.tar.zst python-1:3.13.0-1-x86_64.pkg.tar.zst.sig tzdata-2026a-2-x86_64.pkg.tar.zst tzdata-2026a-2-x86_64.pkg.tar.zst.sig "
check "the newest of each package, with its signature (epoch, pkgrel, numeric order)" [ "$left" == "$want" ]
bash "$ROOT/packaging/prune-pkg-cache.sh" "$d" >/dev/null
check "a second run changes nothing" [ "$(listing)" == "$want" ]
check "a missing directory is not an error" bash "$ROOT/packaging/prune-pkg-cache.sh" "$d/none"
echo "prune-pkg-cache: $pass passed, $fail failed"
((fail == 0))
