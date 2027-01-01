# 0409. The shell's memory at idle has a budget

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0037 (the speed summary and its budgets), ADR 0396 (the
  login bench measures memory at idle)

## Context

The login bench (ADR 0396) reads the shell's resident memory at idle on
every bench boot, but the bench runs only when it is dispatched. Nothing
on a pull request or on main said when the shell grew: a leak, a new
module loaded at start or a larger cache would reach a release unseen. An
audit of the desktop's speed named a CI gate on the shell's idle memory
(its item 15), next to the login time, which the speed summary already
holds to a budget.

## Decision

1. **Measured on every install run:** on boot 1, once the desktop is
   complete and has drawn its 10 s, the guest (`tests/e2e/iso-guest.sh`)
   reads the shell's `VmRSS` (`e2e_rss_mb` in `handoff-lib.sh`; the
   shell's process found as the login bench finds it, `quickshell`, else
   `qs`) and says `E2E-TIME shell-idle-rss-mb N`. The runner
   (`iso-x86_64.sh`) takes it with `e2e_boot_idle_mb`, which always
   succeeds (a log without it is not checked, never a stopped runner),
   and writes it to `shell-idle-mb`; the install job gives
   it as `shell_idle_mb` and keeps the file with its logs.
2. **Held to a budget:** `tests/ci/speed-summary.py` says it with the
   timings and checks it against `SHELL_IDLE_BUDGET_MB` = 600 like the
   login: over it, the summary exits 3 and the Speed summary check is red;
   not measured, it is said and never counted.
3. **The budget's source:** the login bench read 440 to 483 MB for the
   same shell at idle over 17 boots of main's ISO (run 53074493795,
   `idle_shell_mb`, software rendering). 600 MB is about a fifth above the
   highest: a growth of some 100 MB or more is over it, the runners'
   spread is not. As ADR 0037 says for every budget, it is lowered when
   the shell gets smaller for good, and raising it needs the run that made
   it necessary, written here.

## Consequences

A pull request that makes the shell hold 100 MB more at idle turns the
Speed summary red on its ISO E2E run. `VmRSS` counts the shell's share of
shared libraries and mapped buffers too; it is what the bench has read
since ADR 0396, so the two compare. The install job's VM and moment
differ a little from the bench's (10 s after the desktop is complete,
before any pressure); the first install runs with this change say
whether the budget sits where the bench put it.

## Tests

- `tests/speed_summary_test.sh`: the budget set; within, over (exit 3 and
  the error line), not measured; the workflow step carries it to the job
  summary (10 failed before).
- `tests/shell_idle_memory_gate_test.sh`: `e2e_rss_mb` from stand-in
  `/proc` files (a reading, under a MB, no `VmRSS`, a gone process, no
  PID); `e2e_boot_idle_mb` from stand-in boot logs (a reading, CR LF, no
  line and no log under `set -Eeuo pipefail`); the guest's line after the
  shell has drawn; the runner's file; the
  workflow's output, artifact, env and argument; the record indexed.
