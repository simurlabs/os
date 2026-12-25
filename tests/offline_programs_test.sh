#!/usr/bin/env bash
# ADR 0324: every program the installed system runs comes from a package
# the install puts on the machine from the medium, so nothing a feature
# needs is missing after an install without a network.
#
# packaging/programs.tsv names each program the shell, the simurvan
# commands, the session scripts, the desktop's keys and the system's units
# run, with its package and the listed package that brings it; this holds
# the tree to the table (tests/offline_programs.py) and checks
# iso/root-image.sh's root_programs, which holds every built root to it.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
refuse() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; else PASS=$((PASS + 1)); fi
}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

check "0324: every program the system runs is in packaging/programs.tsv, from a package the install lists" \
    python3 "$ROOT/tests/offline_programs.py" "$ROOT"

# A copy of what the check reads, to change.
copy() {
    rm -rf -- "$tmp/t"
    mkdir -p "$tmp/t"
    (cd "$ROOT" && tar -cf - shell crates system installer/packages packaging/programs.tsv) | tar -xf - -C "$tmp/t"
}
says() { # says WORD CMD...: the command fails and says WORD
    local want=$1
    shift
    ! "$@" >"$tmp/out" 2>&1 && grep -qF -- "$want" "$tmp/out"
}

copy
printf '\nProcess { command: ["fprintd-enroll", "-f", "right-index-finger"] }\n' >>"$tmp/t/shell/shell.qml"
check "0324: a program the shell runs that the table lacks is refused" \
    says "fprintd-enroll (shell/shell.qml) is run but not in" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '1i fn more() { let _ = std::process::Command::new("nvme").status(); }' "$tmp/t/crates/simurvan-status/src/lib.rs"
check "0324: ... and one the simurvan commands run" \
    says "nvme (crates/simurvan-status/src/lib.rs) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'tidy() {\n    wipefs -n /dev/x\n}\n' >>"$tmp/t/system/usr/share/simurvan/bin/lock"
check "0324: ... and one a session script runs" \
    says "wipefs (system/usr/share/simurvan/bin/lock) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'hl.bind("SUPER + X", run("btop"))\n' >>"$tmp/t/system/usr/share/simurvan/hypr/keys.lua"
check "0324: ... and one the desktop's keys run" \
    says "btop (system/usr/share/simurvan/hypr/keys.lua) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '/^ddcutil\t/s/\tddcutil$/\tddcutil-extra/' "$tmp/t/packaging/programs.tsv"
sed -i '/^ddcutil\t/s/\tddcutil\t/\tddcutil-git\t/' "$tmp/t/packaging/programs.tsv"
check "0324: a program whose package the install does not list is refused" \
    says "which the install does not list" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '/"ddcutil",$/d' "$tmp/t/crates/simurvan-system/src/baseline.rs"
check "0324: ... so taking a package out of the install fails while a feature still runs its program" \
    says "ddcutil comes with ddcutil through ddcutil, which the install does not list" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'nvme\tnvme-cli\tbase\n' >>"$tmp/t/packaging/programs.tsv"
check "0324: a row for a program nothing runs is refused (the table stays exact)" \
    says "nvme is no longer run anywhere" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'curl\tcurl\tbase\n' >>"$tmp/t/packaging/programs.tsv"
check "0324: a program twice is refused" \
    says "curl twice" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

# root_programs: every built root holds every program of the table.
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
mkdir -p "$tmp/root/usr/bin"
while IFS=$'\t' read -r prog _ _; do
    [[ -z $prog || $prog == \#* ]] && continue
    printf '#!/bin/sh\n' >"$tmp/root/usr/bin/$prog"
    chmod +x "$tmp/root/usr/bin/$prog"
done <"$ROOT/packaging/programs.tsv"
check "0324: a built root with every program passes" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/ddcutil"
check "0324: a built root without one fails and names it, its package and what brings it" \
    says "ddcutil (from ddcutil, through ddcutil) is not in the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
refuse "0324: no table, no pass" root_programs "$tmp/root" "$tmp/none.tsv"
# shellcheck disable=SC2016 # the line as written in make-image.sh
check "0324: every ISO build holds its built root to the table" \
    grep -qF 'root_programs "$tgt" "$HERE/../packaging/programs.tsv" ||' "$ROOT/iso/make-image.sh"

printf 'offline programs: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
