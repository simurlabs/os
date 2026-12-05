#!/usr/bin/env bash
# tests/ci/install_budget.py (ADR 0051): what the person waited after
# confirming, by the installer's own clock, against the job's budget; the
# E2E-TIMES lines the live system prints (tests/e2e/live-lib.sh, e2e_times);
# and where the E2E scripts and the workflow use them.
# The checks below look for lines of other scripts as written, $ and all.
# shellcheck disable=SC2016
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
B=$ROOT/tests/ci/install_budget.py
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { # ok NAME COMMAND...
    local name=$1; shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
HEADER='# simurvan install-times 1: kind, number, name, seconds'
times() { # times TOTAL RELEASE WAITED: an install-times.tsv of a finished run
    printf '%s\ncpus\t4\n' "$HEADER"
    printf 'step\t1\tUse Simurvan'"'"'s snapshot of Arch\t0.1\nstep\t7\tInstall the base system\t%s\nstep\t10\tAdd Simurvan\t14.8\n' "$(python3 -c "print(round($1 - 15.2, 1))")"
    printf 'total\t%s\nrelease\t%s\nwaited\t%s\n' "$1" "$2" "$3"
}
serial() { # serial FILE TIMES_FILE: a serial log with an earlier run's lines, noise, then FILE's lines
    {
        printf 'boot noise\r\n'
        printf 'E2E-TIMES %s\nE2E-TIMES cpus\t4\nE2E-TIMES step\t1\tx\t0.1\n' "$HEADER"
        printf '[  12.5] kernel: something\r\n'
        # shellcheck source=tests/e2e/live-lib.sh disable=SC1091
        (source "$ROOT/tests/e2e/live-lib.sh"; e2e_times "$2") | sed 's/$/\r/'
        printf 'ISO-E2E: PASS after\n'
    } >"$1"
}
events() { # events FILE MS: the installer's events, the last run installed at MS
    printf '{"v":1,"seq":1,"ms":0,"event":"start","step":0,"name":"A"}\n{"v":1,"seq":2,"ms":9000,"event":"installed"}\n' >"$1"
    printf '{"v":1,"seq":1,"ms":1,"event":"start","step":0,"name":"A"}\n\x00{"v":1,"seq":31,"ms":%s,"event":"installed"}\n' "$2" >>"$1"
}
check() { # check NAME SERIAL [EVENTS]: output in $out, exit in $rc
    out=$(python3 "$B" check "$@" 2>&1)
    rc=$?
}
has() { grep -qF -- "$1" <<<"$out"; }

# Within the budget: the last run's lines, written out whole.
times 60.6 1.2 61.8 >"$T/a.tsv"
serial "$T/a.log" "$T/a.tsv"
events "$T/a.jsonl" 60612
mkdir -p "$T/out"
check install "$T/a.log" "$T/out" "$T/a.jsonl"
ok "within: exit 0 ($rc)" test "$rc" -eq 0
ok "within: PASS line" has "PASS install budget (install): waited 61.8 s, within 90 s (ADR 0051)"
ok "within: the total agrees with the installed event" has "total 60.6 s agrees with the installed event (60.6 s)"
ok "within: the steps, the processors, the slowest" has "3 steps 60.3 s, install 60.6 s, letting go of the disk 1.2 s, waited 61.8 s on 4 processors; slowest: [7] Install the base system 45.4 s"
ok "the last run's file, written out" diff "$T/a.tsv" "$T/out/install-times.tsv"
# On the budget is within; a tenth over is over (exit 3), and says so.
times 88.8 1.2 90.0 >"$T/b.tsv"
serial "$T/b.log" "$T/b.tsv"
check install "$T/b.log" "$T/out"
ok "exactly the budget: within ($rc)" test "$rc" -eq 0
times 88.9 1.2 90.1 >"$T/c.tsv"
serial "$T/c.log" "$T/c.tsv"
check install "$T/c.log" "$T/out"
ok "over: exit 3 ($rc)" test "$rc" -eq 3
ok "over: FAIL line" has "FAIL install budget (install): waited 90.1 s, over its budget of 90 s (ADR 0051)"
# The dual-boot job's own budget.
check dualboot "$T/c.log" "$T/out"
ok "the slow end's budget: 90.1 s within 150 s ($rc)" test "$rc" -eq 0
times 140.0 10.1 150.1 >"$T/d.tsv"
serial "$T/d.log" "$T/d.tsv"
check dualboot "$T/d.log" "$T/out"
ok "the slow end over its budget: exit 3 ($rc)" test "$rc" -eq 3
# Missing, malformed, unfinished, disagreeing: exit 2, never a pass.
printf 'no times here\n' >"$T/e.log"
check install "$T/e.log" "$T/out"
ok "no lines: exit 2 ($rc)" test "$rc" -eq 2
serial "$T/f.log" "$T/nonexistent.tsv"
check install "$T/f.log" "$T/out"
ok "the guest's file missing: exit 2 ($rc)" test "$rc" -eq 2
ok "the guest's file missing: said" has "# missing: $T/nonexistent.tsv"
{ printf '%s\ncpus\t2\nstep\t1\tx\t0.1\n' "$HEADER"; } >"$T/g.tsv"
serial "$T/g.log" "$T/g.tsv"
check install "$T/g.log" "$T/out"
ok "a stopped run (no total): exit 2 ($rc)" test "$rc" -eq 2
{ times 60.6 1.2 61.8; printf 'speed\tfast\n'; } >"$T/h.tsv"
serial "$T/h.log" "$T/h.tsv"
check install "$T/h.log" "$T/out"
ok "a line of another format: exit 2 ($rc)" test "$rc" -eq 2
events "$T/i.jsonl" 70100
check install "$T/a.log" "$T/out" "$T/i.jsonl"
ok "a total 9.5 s from the installed event: exit 2 ($rc)" test "$rc" -eq 2
printf '{"v":1,"seq":1,"ms":1,"event":"start","step":0,"name":"A"}\n' >"$T/j.jsonl"
check install "$T/a.log" "$T/out" "$T/j.jsonl"
ok "no installed event: exit 2 ($rc)" test "$rc" -eq 2
events "$T/k.jsonl" 62500
check install "$T/a.log" "$T/out" "$T/k.jsonl"
ok "1.9 s apart still agree ($rc)" test "$rc" -eq 0
check nosuchjob "$T/a.log" "$T/out"
ok "an unknown budget: exit 2 ($rc)" test "$rc" -eq 2
out=$(python3 "$B" 2>&1); rc=$?
ok "no arguments: usage, exit 2" test "$rc" -eq 2
# The speed summary's whole seconds: rounded up, nothing without a wait.
ok "seconds: 61.8 is 62" test "$(python3 "$B" seconds "$T/a.tsv")" = 62
ok "seconds: 90.0 is 90" test "$(python3 "$B" seconds "$T/b.tsv")" = 90
times 59.0 1.2 60.2 >"$T/r.tsv"
ok "seconds: 60.2 is 61, never rounded down" test "$(python3 "$B" seconds "$T/r.tsv")" = 61
ok "seconds: a stopped run says nothing" test -z "$(python3 "$B" seconds "$T/g.tsv")"
ok "seconds: no file says nothing, exit 0" test -z "$(python3 "$B" seconds "$T/none.tsv")"

# One format: the header the installer writes is the one read here.
rs=$(sed -n 's/^pub const HEADER: &str = "\(.*\)";$/\1/p' "$ROOT/crates/simurvan-install-core/src/timing.rs")
ok "timing.rs writes the header this test and the script read ($rs)" test "$rs" = "$HEADER"
ok "install_budget.py reads that header" grep -qF 'HEADER = "# simurvan install-times 1:"' "$B"
ok "timing.rs keeps the file where e2e_times reads it" \
    grep -qF 'pub const TIMES: &str = "/run/simurvan/install-times.tsv";' "$ROOT/crates/simurvan-install-core/src/timing.rs"
ok "e2e_times reads that file by default" grep -qF 'local f=${1:-/run/simurvan/install-times.tsv}' "$ROOT/tests/e2e/live-lib.sh"

# The budgets are ADR 0051's, and the target is 90 s.
budget() { python3 -c "import importlib.util as u; s=u.spec_from_file_location('b', '$B'); m=u.module_from_spec(s); s.loader.exec_module(m); print($1)"; }
ADR=$(find "$ROOT/docs/adr" -maxdepth 1 -name '0051-*.md' | head -n1)
ok "ADR 0051 is there" test -f "$ADR"
ok "the target is 90 s" test "$(budget m.TARGET_S)" = 90
ok "the install job's budget is the target" test "$(budget "m.BUDGETS['install']")" = "$(budget m.TARGET_S)"
for job in install dualboot; do
    n=$(budget "m.BUDGETS['$job']")
    ok "ADR 0051 states the $job budget ($n s)" grep -qE "^ *\| \`$job\` \|.*\| \*\*$n s\*\* \|" "$ADR"
done

# Where they are used.
X=$ROOT/tests/e2e/iso-x86_64.sh D=$ROOT/tests/e2e/dualboot-x86_64.sh W=$ROOT/.github/workflows/iso-e2e.yml
ok "iso-x86_64.sh checks the install against its events" \
    grep -qF 'python3 "$HERE/../ci/install_budget.py" check install "$WORK/install.log" "$WORK" "$WORK/install-events.jsonl" || budget_rc=$?' "$X"
ok "iso-x86_64.sh fails the run on it, at the end" grep -qF 'say "FAIL the install'"'"'s time (install-times.tsv; tests/ci/install_budget.py exit $budget_rc, ADR 0051)"' "$X"
ok "iso-x86_64.sh judges it only under KVM" grep -qF 'if ((budget_rc)) && [[ ${accel[1]} != kvm ]]; then' "$X"
ok "dualboot-x86_64.sh checks its own budget" \
    grep -qF 'python3 "$HERE/../ci/install_budget.py" check dualboot "$WORK/install.log" "$WORK" || budget_rc=$?' "$D"
ok "dualboot-x86_64.sh fails the run on it" grep -qF 'echo "E2E: FAIL the install'"'"'s time' "$D"
ok "the install VM gets ISO_E2E_INSTALL_CPUS processors" grep -qF '[[ $name == install ]] && cpus=$ISO_E2E_INSTALL_CPUS' "$X"
ok "every VM of iso-x86_64.sh takes its processors from cpus" bash -c "! grep -qE 'qemu-system-x86_64 .*-smp [0-9]' '$X'"
ok "the dual-boot VM keeps two processors" grep -qF -- '-smp 2 -m 2048' "$D"
# The install VM's processors: four on a runner with four or more, two
# otherwise, the variable when set (and refused when not a number).
cpus_for() { # cpus_for NPROC [VALUE]: what iso-x86_64.sh's lines give
    local lines
    lines=$(sed -n '/^if \[\[ -z ${ISO_E2E_INSTALL_CPUS:-} \]\]; then$/,/^\[\[ \$ISO_E2E_INSTALL_CPUS =~/p' "$X")
    env -i PATH="$T/bin:$PATH" ${2:+ISO_E2E_INSTALL_CPUS=$2} bash -c "$lines"$'\necho "$ISO_E2E_INSTALL_CPUS"' 2>/dev/null
}
mkdir -p "$T/bin"
for n in 2 4 8; do
    printf '#!/bin/sh\necho %s\n' "$n" >"$T/bin/nproc"
    chmod +x "$T/bin/nproc"
    want=2
    ((n >= 4)) && want=4
    ok "a runner with $n processors: the install VM gets $want" test "$(cpus_for "$n")" = "$want"
done
ok "ISO_E2E_INSTALL_CPUS=3 is taken" test "$(cpus_for 8 3)" = 3
refused() { ! cpus_for 8 x >/dev/null; }
ok "ISO_E2E_INSTALL_CPUS=x is refused" refused
ok "iso-live.sh prints the times after the finished install" grep -qxF 'e2e_times' "$ROOT/tests/e2e/iso-live.sh"
ok "dual-live.sh prints the times after the install" grep -qxF '    e2e_times' "$ROOT/tests/e2e/dual-live.sh"
ok "the workflow gives the speed summary the installer's wait" \
    grep -qF 'echo "installed=$(python3 tests/ci/install_budget.py seconds /tmp/iso-e2e/install-times.tsv)"' "$W"
ok "the summary job checks out tests/ci, where install_budget.py is" grep -qE '^ +sparse-checkout: tests/ci$' "$W"
ok "the install job publishes install-times.tsv (*.tsv)" grep -qF '/tmp/iso-e2e/*.tsv' "$W"
ok "the CI shell job runs this test" grep -qF 'bash tests/install_budget_test.sh' "$ROOT/.github/workflows/ci.yml"

echo "install-budget: $PASS passed, $FAIL failed"
((FAIL == 0))
