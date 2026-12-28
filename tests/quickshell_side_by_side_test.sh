#!/usr/bin/env bash
# shellcheck disable=SC2016  # literal $ in the bash -c checks
# ADR 0327: Simurvan's Quickshell patch (packaging/quickshell/
# side-by-side.patch), whose polkit agent reads a fingerprint beside the
# password. Its plan (sidebyside.hpp, the standard library only) is taken
# out of the patch, built and walked through each way a request can go
# (tests/quickshell_side_by_side_test.cpp); the patch is checked to be
# the one the PKGBUILD carries, applied in prepare(), and to touch only
# the polkit service.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PATCH=$ROOT/packaging/quickshell/side-by-side.patch
PKGBUILD=$ROOT/packaging/quickshell/PKGBUILD
PASS=0
FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# The header, as the patch creates it.
awk '
    /^diff --git / { on = ($0 ~ /sidebyside\.hpp$/); next }
    on && /^\+\+\+ / { body = 1; next }
    on && body && /^\+/ { print substr($0, 2) }
' "$PATCH" >"$work/sidebyside.hpp"
check "the patch creates sidebyside.hpp" grep -q 'class Plan' "$work/sidebyside.hpp"
check "... depending on the standard library alone" \
    bash -c '! grep -E "^#include <" "$1" | grep -vE "<(cstddef|map|set|vector)>"' _ "$work/sidebyside.hpp"
CXX=${CXX:-g++}
if "$CXX" -std=c++20 -Wall -Wextra -Werror -I"$work" -o "$work/plan" "$ROOT/tests/quickshell_side_by_side_test.cpp" 2>"$work/cc.log"; then
    PASS=$((PASS + 1))
    out=$("$work/plan")
    rc=$?
    printf '%s\n' "$out" | grep '^FAIL ' || true
    check "the plan: every way a request goes (exit 0)" test "$rc" -eq 0
    check "... all of them reached" bash -c '[[ $1 =~ side\ by\ side:\ ([0-9]+)\ passed,\ 0\ failed ]] && ((BASH_REMATCH[1] >= 28))' _ "$out"
else
    FAIL=$((FAIL + 1))
    printf 'FAIL the plan builds\n'
    cat "$work/cc.log"
fi

# The patch the package carries.
files=$(grep -E '^diff --git ' "$PATCH" | awk '{ sub(/^b\//, "", $4); print $4 }' | sort | tr '\n' ' ')
check "the patch touches the polkit service only (flow, its plan)" \
    test "$files" = "src/services/polkit/flow.cpp src/services/polkit/flow.hpp src/services/polkit/sidebyside.hpp "
sum=$(sha256sum "$PATCH" | cut -d' ' -f1)
check "the PKGBUILD carries this patch, by its sum" grep -q "'$sum'" "$PKGBUILD"
check "... in its sources" grep -qE '^ +side-by-side\.patch\)?$' "$PKGBUILD"
check "... applied in prepare()" grep -qxF '	patch -Np1 --no-backup-if-mismatch -i ../side-by-side.patch' "$PKGBUILD"
check "... with a new pkgrel (another build of 0.3.2; 1.4 adds ADR 0364's patch)" grep -qx 'pkgrel=1.4' "$PKGBUILD"
check "the source is the tag from git, never the forge's remade archive, with makepkg's sum for it" \
    bash -c 'grep -qF "source=(\"\$pkgname::git+\$url.git#tag=v\$pkgver\"" "$1" && grep -qF "sha256sums=('"'"'eeef0482d592600f02d62b92f06656022ec8f1d86cfadd575fc76d222b93f4e8'"'"'" "$1" && ! grep -q "archive/v" "$1"' _ "$PKGBUILD"
check "... git to fetch it" bash -c 'sed -n "/^makedepends=(/,/)/p" "$1" | grep -qw git' _ "$PKGBUILD"
check "the flow exposes the reader to QML" \
    bash -c 'for p in readerActive readerMessage readerIsError readerStopped isRefused; do grep -q "Q_PROPERTY(.* $p READ" "$1" || exit 1; done' _ "$PATCH"

echo "quickshell side by side: $PASS passed, $FAIL failed"
((FAIL == 0))
