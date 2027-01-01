# 0411. Boot time is said on every ISO run

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0037 (the speed summary and its budgets), ADR 0409 (the shell's idle memory has a budget), ADR 0396 (the login bench)

## Context

An audit of the system's speed asked for CI budgets on three measures:
the login (held since ADR 0036), the shell's memory at idle (ADR 0409),
and the boot. The boot had none: only the login bench, run by hand,
reads it (`k_greeter`, `k_greetd`), so a change that slows the boot is
seen only if someone runs the bench. A budget is set from what CI
measured on the same job (ADR 0037's rule); no ISO run measures the boot
yet, and the bench's VM is not the install job's, so its numbers (first
boots reached greetd at 4598 to 5356 ms and the login screen at 6823
to 8075 ms in runs 53077823541 and
53082966869) cannot set it.

## Decision

1. **Boot 1 of every ISO E2E install run says its boot time**: the
   guest reads systemd's own stamp of greetd.service, the login screen's
   service (`ActiveEnterTimestampMonotonic`, µs from the kernel's start,
   the initrd included; the login bench's `k_greetd`) once the desktop is
   complete, and says `E2E-TIME kernel-to-greetd-ms N`. Not
   graphical.target, what `systemd-analyze` reports: the test itself
   runs as a oneshot unit wanted by multi-user.target, which holds both
   targets until it ends, so their stamp is still 0 when it reads
   (Greptile on #505).
2. The runner takes the first reading from boot 1's log into
   `kernel-to-greetd-ms` (a log without it leaves nothing and never
   stops the runner); the install job outputs it and keeps it with its
   logs; the speed summary says it in its install section.
3. **No budget yet.** The line says so. The budget follows from these
   runs' readings, with headroom for the runners' spread, in an
   amendment here, as every other budget was set.

## Consequences

- Every ISO run's summary carries the boot time, so a slower boot is
  visible on the pull request that causes it, and the readings the
  budget needs accumulate with no extra runs.
- The line is boot 1: it carries the installer's first-boot work, as
  the login and idle-memory measures do; the budget will be read against
  boot 1's numbers only.

## Tests

- `tests/boot_time_said_test.sh`: the µs to ms reading (0 and non-numbers
  give nothing), the guest's line, the runner's pick (first reading,
  CR LF, no line, no log, all under `set -Eeuo pipefail`), the workflow's
  way to the summary, and the summary's line: said when measured, never
  a budget row, never over, absent when not measured (21 of 23 failed
  before the change).
