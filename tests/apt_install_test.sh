#!/usr/bin/env bash
# tests/ci/apt-install.sh (audit FLAKE-5): a runner whose `apt-get update`
# exits 0 with the Ubuntu archive's index missing (ISO E2E job
# 148876704251) installs nothing until every package has a candidate,
# updates again a bounded number of times, prints its sources each time,
# and at last fails naming every package it could not find. Stand-ins for
# apt-get, apt-cache and sudo, no network, no root.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
AI=$ROOT/tests/ci/apt-install.sh
PASS=0 FAIL=0
ok() { # ok NAME CMD...
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/bin" "$work/etc/sources.list.d"
export WORK=$work APT_INSTALL_ETC=$work/etc
printf 'Types: deb\nURIs: https://packages.microsoft.com/ubuntu/26.04/prod\n' \
    >"$work/etc/sources.list.d/microsoft-prod.sources"
# apt-get update: takes the next line of $WORK/plan ("RC PACKAGE...": its
# exit status and the packages the index then holds); apt-get install
# records its packages and its DEBIAN_FRONTEND. Every call is logged in $WORK/calls.
cat >"$work/bin/apt-get" <<'S'
#!/usr/bin/env bash
args=" $* "
if [[ $args == *" update "* ]]; then
    echo update >>"$WORK/calls"
    read -r rc pkgs < <(head -n1 "$WORK/plan"); sed -i 1d "$WORK/plan"
    printf '%s\n' "${pkgs:-}" >"$WORK/index"
    echo "Hit:1 https://packages.microsoft.com/ubuntu/26.04/prod resolute InRelease"
    exit "${rc:-0}"
fi
if [[ $args == *" install "* ]]; then
    pkgs=()
    for a in "$@"; do [[ $a == -* || $a == install || $a == Acquire::* ]] || pkgs+=("$a"); done
    echo "${DEBIAN_FRONTEND:-unset}" >"$WORK/frontend"
    printf '%s ' "${pkgs[@]}" >>"$WORK/calls"
    echo >>"$WORK/calls"
    for a in "${pkgs[@]}"; do
        grep -qw -- "$a" "$WORK/index" || { echo "E: Unable to locate package $a" >&2; exit 100; }
    done
    exit 0
fi
exit 64
S
# apt-cache policy PKG: a candidate when the index holds PKG, nothing (as
# apt does for a name it never heard of) when not; with no PKG, the index.
cat >"$work/bin/apt-cache" <<'S'
#!/usr/bin/env bash
[[ $1 == policy ]] || exit 64
if (($# == 1)); then echo "Package files:"; echo " 100 /var/lib/dpkg/status"; exit 0; fi
if grep -qw -- "$2" "$WORK/index" 2>/dev/null; then
    printf '%s:\n  Installed: (none)\n  Candidate: 1.0-1\n' "$2"
elif [[ $2 == none-* ]]; then
    printf '%s:\n  Installed: (none)\n  Candidate: (none)\n' "$2"
fi
exit 0
S
# sudo: runs its command, VAR=value words first as real sudo does.
cat >"$work/bin/sudo" <<'S'
#!/usr/bin/env bash
while [[ ${1:-} == *=* ]]; do export "${1?}"; shift; done
exec "$@"
S
chmod +x "$work/bin/"*
export PATH=$work/bin:$PATH

# try PLAN_LINE...: the helper for qemu-system-x86 ovmf with these update
# answers and no delay; its status in $work/rc, its output in $work/out.
try() {
    rm -f "$work/calls" "$work/index"
    printf '%s\n' "$@" >"$work/plan"
    bash "$AI" --delay 0 qemu-system-x86 ovmf >"$work/out" 2>&1
    echo $? >"$work/rc"
}
rc() { [[ $(cat "$work/rc") == "$1" ]]; }
updates() { [[ $(grep -cx update "$work/calls" 2>/dev/null || true) == "$1" ]]; }
installs() { [[ $(grep -vcx update "$work/calls" 2>/dev/null || true) == "$1" ]]; }
says() { grep -qF -- "$1" "$work/out"; }
lacks() { ! grep -qF -- "$1" "$work/out"; }

# A healthy runner: one update, one install, no noise.
try "0 qemu-system-x86 ovmf"
ok "healthy: exit 0" rc 0
ok "healthy: one update" updates 1
ok "healthy: one install" installs 1
ok "healthy: installs exactly what was named" grep -qx 'qemu-system-x86 ovmf ' "$work/calls"
ok "healthy: no warning" lacks '::warning::'
ok "healthy: install is noninteractive through sudo" grep -qx noninteractive "$work/frontend"
ok "healthy: no sources dump" lacks '--- apt sources'

# Job 148876704251: update exits 0 with only Microsoft's repository, then
# the archive is back. Nothing is installed from the empty index.
try "0" "0 qemu-system-x86 ovmf"
ok "empty index once: exit 0" rc 0
ok "empty index once: updated again" updates 2
ok "empty index once: installed once, after the index had them" installs 1
ok "empty index once: warning names both packages" says '::warning::apt-install: attempt 1 of 3: no install candidate for: qemu-system-x86 ovmf'
ok "empty index once: prints the sources it has" says 'packages.microsoft.com/ubuntu/26.04/prod'
ok "empty index once: prints the source file's name" says "--- $work/etc/sources.list.d/microsoft-prod.sources"
ok "empty index once: prints apt's index" says 'Package files:'
ok "empty index once: never 'Unable to locate'" lacks 'Unable to locate'

# The index never comes back: bounded, loud, names every missing package,
# installs nothing.
try "0" "0" "0" "0"
ok "empty index: exit 1" rc 1
ok "empty index: three updates, not four" updates 3
ok "empty index: nothing installed" installs 0
ok "empty index: error names the missing packages" says '::error::apt-install: no install candidate for: qemu-system-x86 ovmf'
ok "empty index: error says how many updates" says 'after 3 apt-get update attempts'
ok "empty index: never 'Unable to locate'" lacks 'Unable to locate'

# Only one package is missing: only that one is named.
try "0 qemu-system-x86" "0 qemu-system-x86" "0 qemu-system-x86"
ok "one missing: exit 1" rc 1
ok "one missing: names ovmf" says 'no install candidate for: ovmf ('
ok "one missing: does not name qemu-system-x86" lacks 'for: qemu-system-x86'

# A failing update is retried too, then installs.
try "100" "0 qemu-system-x86 ovmf"
ok "update fails once: exit 0" rc 0
ok "update fails once: retried" updates 2
ok "update fails once: warning says so" says 'attempt 1 of 3: apt-get update failed'
try "100" "100" "100"
ok "update always fails: exit 1" rc 1
ok "update always fails: error" says '::error::apt-install: apt-get update failed, after 3 apt-get update attempts'
ok "update always fails: nothing installed" installs 0

# "Candidate: (none)" (known to apt, installable from nowhere) is missing.
rm -f "$work/calls"
printf '0 x\n0 x\n' >"$work/plan"
bash "$AI" --attempts 2 --delay 0 none-pkg >"$work/out" 2>&1
echo $? >"$work/rc"
ok "candidate none: exit 1" rc 1
ok "candidate none: --attempts 2 bounds it" updates 2
ok "candidate none: named" says 'no install candidate for: none-pkg'

# Bad arguments: refused before apt runs.
rm -f "$work/calls"
bash "$AI" >/dev/null 2>&1
ok "no package: exit 2" test $? -eq 2
bash "$AI" --attempts 9 ovmf >/dev/null 2>&1
ok "--attempts 9: exit 2" test $? -eq 2
bash "$AI" --delay 500 ovmf >/dev/null 2>&1
ok "--delay 500: exit 2" test $? -eq 2
bash "$AI" -y ovmf >/dev/null 2>&1
ok "an option as a package: exit 2" test $? -eq 2
ok "bad arguments: apt never ran" test ! -e "$work/calls"

printf 'apt_install_test: %s passed, %s failed\n' "$PASS" "$FAIL"
((FAIL == 0))
