# 0406. No soft floor the session does not fill

- Status: proposed
- Date: 2027-01-01
- Amends: ADR 0395 (drops its `MemoryLow=2G`; corrects its claim that
  nothing is set aside unused)
- Builds on: ADR 0394 (the login bench), ADR 0402 (the pressure app)

## Context

ADR 0395 gave the login session `MemoryMin=1G` and `MemoryLow=2G`, passed
down through `user.slice` and `user-.slice`, and said both "protect only
what the session uses; nothing is set aside unused". That holds for the
session's own cgroup, not for its parents. systemd mounts cgroup v2 with
`memory_recursiveprot`: the part of a parent's `memory.low` (and
`memory.min`) its children do not claim is shared out among the children
that claim none themselves. Under `user-UID.slice` the session holds about
500 MB (`idle_desk_mb`, the session scope's `memory.current`), and its
sibling is `user@UID.service`, where the person's apps run. So some
1.5 GB of the 2 GB soft floor went to the apps, a runaway app included,
and the kernel reclaimed the machine's own services (`system.slice`)
before it.

The login bench (ADR 0394) showed it as a worse tail under pressure: the
pressure prober (a system service) timing Hyprland round trips had a
higher p95 after ADR 0395 than before it.

An experiment (run 53074493795, one runner, the ISO of run 53039727158,
four boots per variant, a variant per boot) changed one thing at a time
(median p95 of the round trips under pressure, range in brackets; time
the prober waited on memory, the `some` total of its cgroup's
`memory.pressure`):

| Variant                                  | p95 (ms)         | prober stall (ms) |
|------------------------------------------|------------------|-------------------|
| as shipped (ADR 0395)                    | 102.5 (93-115)   | 14957             |
| no `MemoryLow` (session and parents)     | 69.5 (66-91)     | 12089             |
| no `MemoryLow`, no `MemoryMin`           | 78 (60-83)       | 11722             |
| `min_ttl_ms` 0                           | 99.5             | -                 |

Removing the soft floor took the tail back; removing the hard floor as
well gained nothing further within the spread, and the MGLRU guard had no
effect either way.

## Decision

1. **No `MemoryLow`** on `session-.scope`, `user.slice` or `user-.slice`.
   The session keeps `MemoryMin=1G` (and its parents pass it down),
   `MemorySwapMax=0`, `CPUWeight=500`, `IOWeight=500` and
   `ManagedOOMPreference=avoid`.
2. **The hard floor stays, knowingly:** the part of the 1 GB the session
   does not use is shared with the apps the same way. The experiment
   showed no gain from dropping it, and it is what keeps the desktop's
   pages in RAM when memory runs out.
3. **The bench says who waited:** `pressure.sh` adds `idle_desk_mb` (the
   session's cgroup at idle) and the memory stall, from the app's start
   to its end, of its own cgroup (`p_probe_stall_ms`) and of the
   session's (`p_desk_stall_ms`); `bench_stats.py` summarises them.

## Consequences

A runaway app gets no protection borrowed from the session, so it is
reclaimed before the system's services. A session that grows past 1 GB
has no soft floor above the hard one; the bench's idle numbers say how
far it is from that. A before/after bench run (ISO of run 52968062454,
main's ISO of run 53039727158, this change) checks the claim.

## Tests

- `tests/memory_pressure_test.sh`: no `MemoryLow` on the session or its
  parents nor anywhere in the system's units, the record indexed (5
  failed before).
- `tests/bench_test.sh`: the cgroup, stall and memory helpers from
  stand-in files, and the keys on the line and in the summary.
