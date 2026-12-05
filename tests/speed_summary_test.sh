#!/usr/bin/env bash
# tests/ci/speed-summary.py (ADR 0037): the speed tables of a run, from
# fixtures of GitHub's API answers and the install job's VM seconds.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
F=$ROOT/tests/fixtures/speed
PASS=0 FAIL=0
has() { # has NAME LINE: the summary holds LINE exactly
    if grep -qxF -- "$2" <<<"$out"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: no line %s\n' "$1" "$2"; fi
}
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
    --timings "$F/timings.tsv" --iso-bytes 2362232012 --compression fast --installed-seconds 61 --login-shell-ms 2840 --steps "$F/steps.tsv" \
    --now 2026-12-03T09:31:00Z) || { echo "FAIL speed-summary.py exited $?"; exit 1; }
has "build job" "| Build the ISO | 8:00 | +0:00 | success |"
has "install job" "| Install from the ISO and test the installed system (x86_64 UEFI VM) | 15:00 | +8:10 | success |"
has "a failed job" "| Live ISO checks | 11:00 | +8:11 | failure |"
has "a running job" "| Speed summary | 0:20 | +23:20 | running |"
has "a skipped job" "| Skipped one |  |  | skipped |"
has "run wall" "This run so far: **23:10** from its first job's start."
has "ISO size" "ISO under test: **2253 MiB** (2362232012 bytes), fast compression (ADR 0037)."
has "install VM" "| install | 430 | ended |"
has "a timeout" "| kernel-boot9 | 60 | timeout |"
has "chains" "Canary chain 265 s, kernel chain 150 s, side by side."
has "installer seconds" "The installer itself: 61 s (its own clock, the install and letting go of the disk, after the cut-off install; ADR 0051)."
has "login to shell" "Login to the shell's layers on boot 1: 2840 ms (logind's session of the user to the island and the rail in hyprctl layers)."
has "other workflow" "| CI | 11:00 | success |"
has "this run" "| ISO E2E | 23:50 | running (this summary) |"
has "a running workflow" "| Limine | 23:55 | running |"
has "a step" "| 7 | Install the base system | 59.6 |"
has "steps together" "Steps together: 60.4 s."
has "whole PR" "Whole pull request: **24:00** so far (still running)."
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --timings /nonexistent \
    --now 2026-12-03T09:31:00Z) || { echo "FAIL speed-summary.py without timings exited $?"; exit 1; }
has "no timings" "The install job left no timings."
grep -q "Login to the shell" <<<"$out" && { FAIL=$((FAIL + 1)); echo "FAIL a login time without a measure"; } || PASS=$((PASS + 1))
# Budgets (ADR 0037, amendment of 2026-12-04): within, over (exit 3 and a
# line on stderr naming the measure), not measured (never counted).
budget() { python3 -c "import importlib.util as u; s=u.spec_from_file_location('s', '$ROOT/tests/ci/speed-summary.py'); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.$1)"; }
IB=$(budget INSTALL_BUDGET_S) LB=$(budget LOGIN_SHELL_BUDGET_MS)
ok() { # ok NAME COMMAND...: COMMAND succeeds
    local name=$1; shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
positive() { [[ $1 =~ ^[1-9][0-9]*$ ]]; }
ok "the install budget is set ('$IB' s)" positive "$IB"
# ADR 0051: one number, in tests/ci/install_budget.py; the summary reads it.
IBB=$(python3 -c "import importlib.util as u; s=u.spec_from_file_location('b', '$ROOT/tests/ci/install_budget.py'); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.BUDGETS['install'])")
ok "the summary's install budget is install_budget.py's ($IB = $IBB)" test "$IB" = "$IBB"
ok "the login budget is set ('$LB' ms)" positive "$LB"
ERR=$(mktemp)
trap 'rm -f "$ERR"' EXIT
run() { # run INSTALLED LOGIN_MS: the summary in $out, its stderr in $err, its exit in $rc
    out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
        --timings "$F/timings.tsv" --installed-seconds "$1" --login-shell-ms "$2" --now 2026-12-03T09:31:00Z 2>"$ERR")
    rc=$? err=$(cat "$ERR")
}
exits() { if [[ $rc == "$2" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: exit %s, not %s\n' "$1" "$rc" "$2"; fi; }
run "$IB" "$LB"
exits "both on their budget" 0
has "install within" "| Install (the installer's own count) | $IB s | $IB s | within |"
has "login within" "| Login to the shell's layers | $LB ms | $LB ms | within |"
ok "within budget writes nothing to stderr" test -z "$err"
run "$((IB + 1))" "$LB"
exits "install over" 3
has "install over" "| Install (the installer's own count) | $((IB + 1)) s | $IB s | **over** |"
ok "install over: the error line" grep -qxF "over budget: Install (the installer's own count): $((IB + 1)) s, over its budget of $IB s (tests/ci/speed-summary.py)" <<<"$err"
has "the tables still written when over" "Canary chain 265 s, kernel chain 150 s, side by side."
run "$IB" "$((LB + 1))"
exits "login over" 3
has "login over" "| Login to the shell's layers | $((LB + 1)) ms | $LB ms | **over** |"
ok "login over: the error line" grep -qxF "over budget: Login to the shell's layers: $((LB + 1)) ms, over its budget of $LB ms (tests/ci/speed-summary.py)" <<<"$err"
run "" ""
exits "nothing measured" 0
has "install not measured" "| Install (the installer's own count) | not measured | $IB s | not checked |"
has "login not measured" "| Login to the shell's layers | not measured | $LB ms | not checked |"
# The runner's CPU (tests/ci/host-cpu.sh): its row is read, never taken
# for a VM, and every seconds line says the CPU class.
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
    --timings "$F/timings-cpu.tsv" --installed-seconds 61) || { echo "FAIL speed-summary.py with a cpu row exited $?"; exit 1; }
has "the CPU class" "Runner CPU class: **AMD EPYC 7763** (4 cores, AMD EPYC 7763 64-Core Processor)."
has "chains on the class" "Canary chain 265 s, kernel chain 150 s, side by side, on AMD EPYC 7763."
has "install VM with a cpu row" "| install | 430 | ended |"
no_cpu_vm() { ! grep -qE '^\| cpu \|' <<<"$out"; }
ok "the cpu row is not a VM" no_cpu_vm
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
    --timings "$F/timings.tsv" --installed-seconds 61) || { echo "FAIL speed-summary.py without a cpu row exited $?"; exit 1; }
has "no cpu row" "Runner CPU class: not logged (no cpu row in timings.tsv)."
has "chains with no class" "Canary chain 265 s, kernel chain 150 s, side by side."
# What tests/ci/host-cpu.sh writes is what the summary reads.
CPUROWS=$(mktemp)
printf 'processor\t: 0\nmodel name\t: Intel(R) Xeon(R) 6975P-C\nprocessor\t: 1\nmodel name\t: Intel(R) Xeon(R) 6975P-C\n' >"$CPUROWS.info"
{ CPUINFO=$CPUROWS.info bash "$ROOT/tests/ci/host-cpu.sh"; printf 'install\t400\tended\n'; } >"$CPUROWS"
out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --timings "$CPUROWS")
rm -f -- "$CPUROWS" "$CPUROWS.info"
has "host-cpu.sh's row read" "Runner CPU class: **Intel Xeon 6975P-C** (2 cores, Intel(R) Xeon(R) 6975P-C)."
has "the VM after it" "| install | 400 | ended |"
echo "speed-summary: $PASS passed, $FAIL failed"
((FAIL == 0))
