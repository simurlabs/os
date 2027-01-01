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
has "installer seconds" "The installer itself: 61 s (its own count, after the cut-off install)."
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
has "install within" "| Install (the installer's own count) | $IB s | $IB s (any CPU class) | within |"
has "login within" "| Login to the shell's layers | $LB ms | $LB ms | within |"
ok "within budget writes nothing to stderr" test -z "$err"
run "$((IB + 1))" "$LB"
exits "install over" 3
has "install over" "| Install (the installer's own count) | $((IB + 1)) s | $IB s (any CPU class) | **over** |"
ok "install over: the error line" grep -qxF "over budget: Install (the installer's own count): $((IB + 1)) s, over its budget of $IB s for any CPU class; slowest step: not measured (tests/ci/speed-summary.py)" <<<"$err"
has "the tables still written when over" "Canary chain 265 s, kernel chain 150 s, side by side."
run "$IB" "$((LB + 1))"
exits "login over" 3
has "login over" "| Login to the shell's layers | $((LB + 1)) ms | $LB ms | **over** |"
ok "login over: the error line" grep -qxF "over budget: Login to the shell's layers: $((LB + 1)) ms, over its budget of $LB ms (tests/ci/speed-summary.py)" <<<"$err"
run "" ""
exits "nothing measured" 0
has "install not measured" "| Install (the installer's own count) | not measured | $IB s (any CPU class) | not checked |"
has "login not measured" "| Login to the shell's layers | not measured | $LB ms | not checked |"
# ADR 0409: the shell's resident memory at idle on boot 1, held to its
# budget like the login: within, over (exit 3, a line naming it), not
# measured (never counted), and said in the timings.
SB=$(budget SHELL_IDLE_BUDGET_MB)
ok "the shell's idle memory budget is set ('$SB' MB)" positive "$SB"
idle() { # idle MB: the summary with the shell's idle memory MB
    out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
        --timings "$F/timings.tsv" --installed-seconds "$IB" --login-shell-ms "$LB" --shell-idle-mb "$1" 2>"$ERR")
    rc=$? err=$(cat "$ERR")
}
idle "$SB"
exits "shell idle on its budget" 0
has "shell idle within" "| The shell's memory at idle (resident) | $SB MB | $SB MB | within |"
has "shell idle said" "The shell's resident memory at idle on boot 1: $SB MB (VmRSS, the desktop complete and 10 s drawn)."
idle "$((SB + 1))"
exits "shell idle over" 3
has "shell idle over" "| The shell's memory at idle (resident) | $((SB + 1)) MB | $SB MB | **over** |"
ok "shell idle over: the error line" grep -qxF "over budget: The shell's memory at idle (resident): $((SB + 1)) MB, over its budget of $SB MB (tests/ci/speed-summary.py)" <<<"$err"
idle ""
exits "shell idle not measured" 0
has "shell idle not measured" "| The shell's memory at idle (resident) | not measured | $SB MB | not checked |"
lacks() { ! grep -qF -- "$1" <<<"$out"; }
ok "shell idle not measured: not said" lacks "resident memory at idle on boot 1"
# R3 (ADR 0051): the install's budget is its runner
# CPU class's, never over the 90 s target; a run over it names its slowest
# step; a class with no budget, or no CPU row, gets the target.
ok "the install target is 90 s or less ('$IB' s)" test "$IB" -le 90
classes() { python3 -c "import importlib.util as u; s=u.spec_from_file_location('s', '$ROOT/tests/ci/speed-summary.py'); m=u.module_from_spec(s); s.loader.exec_module(m); [print(k, v) for k, v in m.INSTALL_BUDGETS_S.items()]"; }
while read -r cls; do
    b=${cls##* } name=${cls% *}
    ok "the budget of $name ($b s) is set and 90 s or less" bash -c "[[ $b =~ ^[1-9][0-9]*$ ]] && ((b <= 90))"
    ok "the budget of $name is keyed in lower case" test "$name" = "${name,,}"
done < <(classes)
CT=$(mktemp)
classrun() { # classrun CLASS INSTALLED [STEPS]
    printf 'cpu\t%s\t4\t%s model\ninstall\t430\tended\n' "$1" "$1" >"$CT"
    out=$(python3 "$ROOT/tests/ci/speed-summary.py" --jobs "$F/jobs.json" --runs "$F/runs.json" --run-id 2 \
        --timings "$CT" --installed-seconds "$2" ${3:+--steps "$3"} 2>"$ERR")
    rc=$? err=$(cat "$ERR")
}
classrun "AMD EPYC 7763" 90 "$F/steps.tsv"
exits "the slowest class on its budget" 0
has "the slowest class's budget" "| Install (the installer's own count) | 90 s | 90 s (AMD EPYC 7763) | within |"
classrun "Intel Xeon 6975P-C" 71 "$F/steps.tsv"
exits "a fast class over its own budget" 3
has "a fast class over" "| Install (the installer's own count) | 71 s | 70 s (Intel Xeon 6975P-C) | **over** |"
ok "a fast class over: the error line names the slowest step" grep -qxF "over budget: Install (the installer's own count): 71 s, over its budget of 70 s for Intel Xeon 6975P-C; slowest step: 7 Install the base system 59.6 s (tests/ci/speed-summary.py)" <<<"$err"
classrun "INTEL XEON PLATINUM 8573C" 85
exits "a class written in capitals is the same class" 0
has "capitals" "| Install (the installer's own count) | 85 s | 85 s (INTEL XEON PLATINUM 8573C) | within |"
# ADR 0051, amendment of 2026-12-18: run 50346973775 (main a24fd56, release
# ISO with the essential apps, Neovim's and Yaru's packages) installed in
# 77 s on this class; that is within its budget now.
classrun "INTEL XEON PLATINUM 8573C" 77 "$F/steps.tsv"
exits "the 8573C run of a24fd56 (77 s) is within its class's budget" 0
classrun "AMD EPYC 9999" 91 "$F/steps.tsv"
exits "an unknown class over the target" 3
has "an unknown class gets the target" "| Install (the installer's own count) | 91 s | $IB s (AMD EPYC 9999, a class with no budget of its own) | **over** |"
rm -f -- "$CT"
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
# The workflow's own step (iso-e2e.yml, Speed summary), run as GitHub runs
# a `shell: bash` step (bash -e -o pipefail): a measure over its budget
# still writes the summary, says each line over budget as an error, and
# fails the step with exit 1. Under -e an exit 3 of the script used to end
# the step at once, with no summary and no reason.
STEP=$(mktemp -d)
python3 - "$ROOT/.github/workflows/iso-e2e.yml" >"$STEP/step.sh" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
runs = [st["run"] for j in jobs.values() for st in j.get("steps", []) if st.get("name") == "Write the speed summary"]
assert len(runs) == 1, runs
print(runs[0])
PY
mkdir -p "$STEP/bin"
cat >"$STEP/bin/gh" <<GH
#!/usr/bin/env bash
case \$2 in
    *"/jobs?"*) cat "$F/jobs.json" ;;
    *) cat "$F/runs.json" ;;
esac
GH
chmod +x "$STEP/bin/gh"
step() { # step INSTALLED: the step's output in $out, its exit in $rc
    out=$(cd "$ROOT" && env PATH="$STEP/bin:$PATH" RUNNER_TEMP="$STEP" GITHUB_STEP_SUMMARY="$STEP/summary.md" \
        GITHUB_REPOSITORY=simurlabs/os GITHUB_RUN_ID=2 HEAD_SHA=0 ISO_BYTES=0 COMPRESSION=release LOGIN_SHELL_MS=2000 SHELL_IDLE_MB=450 KERNEL_TO_GREETD_MS=7431 \
        TIMINGS="$(printf 'cpu\tINTEL XEON PLATINUM 8573C\t4\tmodel\ninstall\t430\tended')" \
        STEPS="$(cat "$F/steps.tsv")" INSTALLED="$1" bash --noprofile --norc -e -o pipefail "$STEP/step.sh" 2>&1)
    rc=$?
}
step 99
exits "the workflow step: an install over its budget fails the step" 1
has "the workflow step: the summary is still written" "| Install (the installer's own count) | 99 s | 85 s (INTEL XEON PLATINUM 8573C) | **over** |"
has "the workflow step: the reason is an error line" "::error::over budget: Install (the installer's own count): 99 s, over its budget of 85 s for INTEL XEON PLATINUM 8573C; slowest step: 7 Install the base system 59.6 s (tests/ci/speed-summary.py)"
ok "the workflow step: the summary is in the job's summary" grep -qF "| 99 s | 85 s (INTEL XEON PLATINUM 8573C) | **over** |" "$STEP/summary.md"
step 70
exits "the workflow step: within its budget" 0
ok "the workflow step: the shell's idle memory reaches the summary (ADR 0409)" grep -qF "| The shell's memory at idle (resident) | 450 MB |" "$STEP/summary.md"
ok "the workflow step: boot 1's time reaches the summary (ADR 0411)" grep -qF "Boot 1, the kernel to greetd (the login screen's service): 7431 ms" "$STEP/summary.md"
rm -rf -- "$STEP"
echo "speed-summary: $PASS passed, $FAIL failed"
((FAIL == 0))
