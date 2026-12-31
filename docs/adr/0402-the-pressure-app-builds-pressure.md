# ADR 0402: The pressure step's app builds pressure

- Status: proposed
- Date: 2026-12-31
- Follows: ADR 0394 (memory pressure measured on a real desktop).

## Context

The app `tests/e2e/pressure.sh` starts in app.slice kept 16 MiB of random
bytes a step in a bash array, each step through a command substitution.
Bash reads that at about 10 MB a second, so within the 120 s limit the app
held about 1.5 GB of the guest's 4 GB: no pressure, nobody stopped it, and
the step measured nothing (bench run 52997763689, both sides:
`p_kill=120003 p_killer=none p_peak_mb=1459`).

## Decision

The app is one awk that keeps every line of random bytes it reads, as
fast as the kernel hands them out (about 160 MB a second in a test
sandbox): `PRESSURE_APP` in `pressure.sh`, run as
`bash -c "$PRESSURE_APP" app [SOURCE]` with `/dev/urandom` as the source.
Given a finite source (tests only) it prints what it holds (`kept_kb`,
its VmRSS). Everything else in the step (the scope, the round trips, who
stopped it) is unchanged.

## Consequences

The step reaches the guest's limits well inside 120 s, so `p_kill`,
`p_killer` and the round trips under pressure mean what ADR 0394 says.
awk is in every base system the script targets.

## Tests

- `tests/bench_test.sh`: the app keeps every byte of 32 MiB it reads
  (failed before: there was no such app); it reads `/dev/urandom` with no
  source; `pressure.sh` starts exactly it.
