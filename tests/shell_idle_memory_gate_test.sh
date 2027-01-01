#!/usr/bin/env bash
# ADR 0409: the shell's resident memory at idle is measured on boot 1 of
# every ISO E2E install run and held to a budget in its speed summary
# (tests/ci/speed-summary.py; its own test checks the budget). Here: the
# guest's reading from stand-in /proc files, and the measure's way from
# the guest to the summary.
# shellcheck disable=SC2016  # literal $ in the grep -F patterns
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
E=$ROOT/tests/e2e
W=$ROOT/.github/workflows/iso-e2e.yml
PASS=0 FAIL=0
ok() { # ok NAME COMMAND...: COMMAND succeeds
    local name=$1
    shift
    if "$@"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"; fi
}
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT

# shellcheck source=tests/e2e/handoff-lib.sh
source "$E/handoff-lib.sh"
mkdir -p "$w/proc/41" "$w/proc/42" "$w/proc/43"
printf 'Name:\tquickshell\nVmPeak:\t 900000 kB\nVmRSS:\t  471552 kB\nRssAnon:\t 200000 kB\n' >"$w/proc/41/status"
printf 'Name:\tkworker\n' >"$w/proc/42/status"
printf 'Name:\tquickshell\nVmRSS:\t  1023 kB\n' >"$w/proc/43/status"
ok "the resident memory of a process in MB (VmRSS, kB to MB, down)" test "$(E2E_PROC=$w/proc e2e_rss_mb 41)" = 460
ok "under a MB is 0" test "$(E2E_PROC=$w/proc e2e_rss_mb 43)" = 0
ok "no VmRSS (a kernel thread): nothing, and 1" bash -c 'source "$1"; out=$(E2E_PROC=$2 e2e_rss_mb 42); rc=$?; [[ -z $out && $rc == 1 ]]' _ "$E/handoff-lib.sh" "$w/proc"
ok "a gone process: nothing, and 1" bash -c 'source "$1"; out=$(E2E_PROC=$2 e2e_rss_mb 44); rc=$?; [[ -z $out && $rc == 1 ]]' _ "$E/handoff-lib.sh" "$w/proc"
ok "no PID: nothing, and 1" bash -c 'source "$1"; out=$(E2E_PROC=$2 e2e_rss_mb ""); rc=$?; [[ -z $out && $rc == 1 ]]' _ "$E/handoff-lib.sh" "$w/proc"

# The guest: once the desktop is complete and has drawn 10 s, the shell's
# reading as a line the runner picks up.
G=$E/iso-guest.sh
ok "guest: says the shell's idle memory" grep -qF 'say "E2E-TIME shell-idle-rss-mb $idle_mb"' "$G"
ok "guest: read with e2e_rss_mb from the shell's process" grep -qF 'idle_mb=$(e2e_rss_mb "$qs_pid")' "$G"
ok "guest: the shell's process, as the login bench finds it" grep -qF 'qs_pid=$(pgrep -u saman -x quickshell | head -n 1)' "$G"
ok "guest: read after the shell has drawn (its 10 s)" bash -c 'awk "/sleep 10   # the shell draws/{d=NR} /E2E-TIME shell-idle-rss-mb/{m=NR} END{exit !(d && m > d)}" "$1"' _ "$G"

# The runner: the reading into its own file, for the job's output. A
# boot log without the line (the guest found no shell) leaves nothing and
# never stops the runner, which runs under set -Eeuo pipefail.
printf 'x\nE2E-TIME login-to-shell-layers 2840\nE2E-TIME shell-idle-rss-mb 461\nE2E-TIME shell-idle-rss-mb 999\n' >"$w/boot1.log"
printf 'x\nNOTE the shell'"'"'s memory at idle: no shell process to read (none)\n' >"$w/none.log"
ok "runner: the first reading from the boot log" test "$(e2e_boot_idle_mb "$w/boot1.log")" = 461
printf '[  12.3] E2E-TIME shell-idle-rss-mb 470\r\n' >"$w/crlf.log"
ok "runner: a serial console's line ending (CR LF)" test "$(e2e_boot_idle_mb "$w/crlf.log")" = 470
ok "runner: a log without it gives nothing and succeeds under set -Eeuo pipefail" bash -c 'set -Eeuo pipefail; source "$1"; out=$(e2e_boot_idle_mb "$2"); [[ -z $out ]]' _ "$E/handoff-lib.sh" "$w/none.log"
ok "runner: no log at all gives nothing and succeeds" bash -c 'set -Eeuo pipefail; source "$1"; out=$(e2e_boot_idle_mb "$2/gone.log"); [[ -z $out ]]' _ "$E/handoff-lib.sh" "$w"
R=$E/iso-x86_64.sh
ok "runner: takes the guest's line from boot 1 with it" grep -qF 'idle_mb=$(e2e_boot_idle_mb "$WORK/boot1.log")' "$R"
ok "runner: writes shell-idle-mb" grep -qF '>"$WORK/shell-idle-mb"' "$R"

# The workflow: the install job's output, kept with its logs, and the
# summary's argument.
ok "workflow: the install job's output" grep -qF 'echo "shell_idle_mb=$(cat /tmp/iso-e2e/shell-idle-mb 2>/dev/null)"' "$W"
ok "workflow: the job declares it" grep -qF 'shell_idle_mb: ${{ steps.speed.outputs.shell_idle_mb }}' "$W"
ok "workflow: kept with the logs" grep -qxF '            /tmp/iso-e2e/shell-idle-mb' "$W"
ok "workflow: the summary's env" grep -qF 'SHELL_IDLE_MB: ${{ needs.install.outputs.shell_idle_mb }}' "$W"
ok "workflow: the summary's argument" grep -qF -- '--shell-idle-mb "$SHELL_IDLE_MB"' "$W"

ok "the record is written and indexed (ADR 0409)" bash -c "[[ -f '$ROOT/docs/adr/0409-the-shell-idle-memory-has-a-budget.md' ]] && grep -qF '0409-the-shell-idle-memory-has-a-budget.md' '$ROOT/docs/adr/README.md'"

echo "shell idle memory gate: $PASS passed, $FAIL failed"
((FAIL == 0))
