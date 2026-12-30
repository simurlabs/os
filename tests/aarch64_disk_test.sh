#!/usr/bin/env bash
# simurvan:lane repo
# The aarch64 build keeps its disk (Packages (aarch64) on cbfddee2 and the
# E2E's build: "rustc-LLVM ERROR: IO failure ... No space left on device" in
# check()). A hosted arm runner cannot be seen from a test, so this holds
# the measures the build takes: the second copy of every package (pacstrap's
# cache) is gone before the build, the build says how much disk it has left
# before it starts and where it fails, and the host tools' apt cache is
# given back. Nothing here needs root.
# shellcheck disable=SC2016  # the strings searched for are code, not expansions
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
no() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
has() { # has <name> <file> <fixed string>
    if grep -qF -- "$3" "$2"; then ok; else no "$1: '$3' not in ${2#"$ROOT"/}"; fi
}
after() { # after <name> <file> <first> <second>: second is on a later line than first
    local a b
    a=$(grep -nF -- "$3" "$2" | head -n1 | cut -d: -f1)
    b=$(grep -nF -- "$4" "$2" | head -n1 | cut -d: -f1)
    if [[ -n $a && -n $b ]] && ((b > a)); then ok; else no "$1: '$4' must come after '$3' in ${2#"$ROOT"/}"; fi
}

R=$ROOT/packaging/aarch64-rootfs.sh B=$ROOT/packaging/build-aarch64.sh
has "cache removed" "$R" 'rm -rf -- "$c/cache"'
after "cache removed after pacstrap" "$R" 'pacstrap -C' 'rm -rf -- "$c/cache"'
# What the build reads afterwards must stay: only the cache goes.
if grep -nE 'rm -rf -- "\$c/(client|key|gnupg)|rm -rf -- "\$W"' "$R" >/dev/null; then no "rootfs removes more than the cache"; else ok; fi
has "key still read by the build" "$B" '$W/client/key.asc'

has "disk said after the root" "$B" 'disk "after the build root"'
has "disk said before the build" "$B" 'disk "before the build"'
has "disk said at a failure" "$B" 'disk "at the failure"'
after "disk said before the build runs" "$B" 'disk "before the build"' 'build-packages.sh /out'

for w in packages-aarch64 e2e; do
    f=$ROOT/.github/workflows/$w.yml
    has "$w: apt cache given back" "$f" 'apt-get clean'
    has "$w: apt lists given back" "$f" 'rm -rf /var/lib/apt/lists/*'
done

# The disk line itself, run: df's columns reach the say on this host.
out=$(bash -c 'W=/tmp; say() { printf "==> %s\n" "$*"; }; '"$(grep -m1 '^disk()' "$B")"'; disk probe' 2>&1)
if [[ $out == '==> disk probe: '*' free/used' ]]; then ok; else no "disk line: $out"; fi

printf 'aarch64_disk_test: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
