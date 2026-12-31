# ADR 0401: The bench's screen helper ends when its VM does

- Status: proposed
- Date: 2026-12-31
- Follows: ADR 0394 (memory pressure measured on a real desktop).

## Context

The login bench starts `tests/e2e/qmp_shots.py` beside each timed boot
with a picture interval of 3600 s: it only watches the login (every
0.1 s until the desktop shows) and takes no periodic picture. Once the
watch ends, the helper slept for the whole interval before it asked QEMU
anything, so it noticed the VM had powered off only an hour later. Before
ADR 0394 the VM was usually gone before the watch ended; with the
pressure step (about two minutes after the login) it never is. Bench run
52997763689 timed every boot at an hour, finished one boot per side and
timed out after 150 minutes.

## Decision

Once nothing is watched, the helper waits at most `IDLE_POLL` (1 s)
between turns and asks QEMU something cheap (`query-status`) on each turn
without a picture due, so the VM's exit ends it within a second. Past its
frame limit it asks on every turn too. Pictures keep their interval.

## Consequences

A boot of the bench takes as long as the VM runs, not an hour; six boots
a side fit the job again. The helper sends at most one more QMP command a
second while it waits.

## Tests

- `tests/qmp_shots_test.sh`: a VM that powers off between pictures an
  hour apart ends the helper (failed before: it outlived the monitor).
