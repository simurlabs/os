#!/usr/bin/env bash
# ADR 0411: boot 1's time from the kernel to graphical.target is measured
# on every ISO E2E install run and said in its speed summary, not yet held
# to a budget: the budget is set from what these runs measure (ADR 0037's
# rule), never from a guess. Here: the guest's reading, the runner's pick
# from the boot log, the way to the summary, and the summary's line.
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
# The guest: systemd's own monotonic stamp of graphical.target (µs from
# the kernel's start, initrd included), in ms, rounded down.
ok "a stamp in µs is ms" test "$(e2e_us_to_ms 7562999)" = 7562
ok "no stamp (0: never reached): nothing, and 1" bash -c 'source "$1"; out=$(e2e_us_to_ms 0); rc=$?; [[ -z $out && $rc == 1 ]]' _ "$E/handoff-lib.sh"
ok "not a number: nothing, and 1" bash -c 'source "$1"; out=$(e2e_us_to_ms "n/a"); rc=$?; [[ -z $out && $rc == 1 ]]' _ "$E/handoff-lib.sh"
G=$E/iso-guest.sh
ok "guest: reads graphical.target's stamp" grep -qF 'systemctl show -P ActiveEnterTimestampMonotonic graphical.target' "$G"
ok "guest: says it" grep -qF 'say "E2E-TIME kernel-to-graphical-ms $graphical_ms"' "$G"

# The runner: the first reading from boot 1's log; a log without it
# leaves nothing and never stops the runner (set -Eeuo pipefail).
printf 'x\nE2E-TIME kernel-to-graphical-ms 7431\nE2E-TIME kernel-to-graphical-ms 9999\n' >"$w/boot1.log"
printf '[  9.1] E2E-TIME kernel-to-graphical-ms 7002\r\n' >"$w/crlf.log"
printf 'x\n' >"$w/none.log"
ok "runner: the first reading" test "$(e2e_boot_time "$w/boot1.log" kernel-to-graphical-ms)" = 7431
ok "runner: a serial console's CR LF" test "$(e2e_boot_time "$w/crlf.log" kernel-to-graphical-ms)" = 7002
ok "runner: the shell's idle memory read the same way" bash -c 'source "$1"; printf "E2E-TIME shell-idle-rss-mb 461\n" >"$2/i.log"; [[ $(e2e_boot_time "$2/i.log" shell-idle-rss-mb) == 461 && $(e2e_boot_idle_mb "$2/i.log") == 461 ]]' _ "$E/handoff-lib.sh" "$w"
ok "runner: none gives nothing and succeeds under set -Eeuo pipefail" bash -c 'set -Eeuo pipefail; source "$1"; out=$(e2e_boot_time "$2" kernel-to-graphical-ms); [[ -z $out ]]' _ "$E/handoff-lib.sh" "$w/none.log"
ok "runner: no log gives nothing and succeeds" bash -c 'set -Eeuo pipefail; source "$1"; out=$(e2e_boot_time "$2/gone.log" kernel-to-graphical-ms); [[ -z $out ]]' _ "$E/handoff-lib.sh" "$w"
R=$E/iso-x86_64.sh
ok "runner: takes it from boot 1" grep -qF 'graphical_ms=$(e2e_boot_time "$WORK/boot1.log" kernel-to-graphical-ms)' "$R"
ok "runner: writes kernel-to-graphical-ms" grep -qF '>"$WORK/kernel-to-graphical-ms"' "$R"

# The workflow.
ok "workflow: the install job's output" grep -qF 'echo "kernel_to_graphical_ms=$(cat /tmp/iso-e2e/kernel-to-graphical-ms 2>/dev/null)"' "$W"
ok "workflow: the job declares it" grep -qF 'kernel_to_graphical_ms: ${{ steps.speed.outputs.kernel_to_graphical_ms }}' "$W"
ok "workflow: kept with the logs" grep -qxF '            /tmp/iso-e2e/kernel-to-graphical-ms' "$W"
ok "workflow: the summary's env" grep -qF 'KERNEL_TO_GRAPHICAL_MS: ${{ needs.install.outputs.kernel_to_graphical_ms }}' "$W"
ok "workflow: the summary's argument" grep -qF -- '--kernel-to-graphical-ms "$KERNEL_TO_GRAPHICAL_MS"' "$W"

# The summary: said, never a budget row, never over.
F=$ROOT/tests/fixtures/speed
S=$ROOT/tests/ci/speed-summary.py
sum() { python3 "$S" --jobs "$F/jobs.json" --runs "$F/runs.json" --timings "$F/timings.tsv" --installed-seconds 60 --login-shell-ms 2000 --shell-idle-mb 450 "$@" 2>/dev/null; }
out=$(sum --kernel-to-graphical-ms 7431); rc=$?
ok "summary: said" grep -qxF "Boot 1, the kernel to graphical.target: 7431 ms (systemd's own stamp, initrd included; said, no budget yet, ADR 0411)." <<<"$out"
ok "summary: no budget row for it" bash -c '! grep -q "graphical.target |" <<<"$1"' _ "$out"
ok "summary: never over for it" test "$rc" = 0
out=$(sum --kernel-to-graphical-ms 999999); rc=$?
ok "summary: a long boot is said and still not over" test "$rc" = 0
out=$(sum)
ok "summary: not measured, not said" bash -c '! grep -q "graphical.target" <<<"$1"' _ "$out"

ok "the record is written and indexed (ADR 0411)" bash -c "[[ -f '$ROOT/docs/adr/0411-boot-time-is-said.md' ]] && grep -qF '0411-boot-time-is-said.md' '$ROOT/docs/adr/README.md'"

echo "boot time said: $PASS passed, $FAIL failed"
((FAIL == 0))
