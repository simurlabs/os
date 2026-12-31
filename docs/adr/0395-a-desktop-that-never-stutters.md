# ADR 0395: The desktop holds its memory, CPU and disk under any load

- Status: proposed
- Date: 2026-12-31
- Amends: ADR 0393 (its session protection and systemd-oomd timing).

## Context

ADR 0393 gave the login session (Hyprland and the shell) a soft floor,
`MemoryLow=512M`. A soft floor gives way exactly when pressure is worst,
the session's pages could still go to zram and stall the desktop on their
way back, and nothing gave the desktop a larger share of the CPU or the
disk when an app saturated them. An audit of comparable systems found
stronger session protection elsewhere (a hard floor, no swap, more CPU)
and the kernel's own thrashing guard in use.

## Decision

1. **The session** (`session-.scope`): `MemoryMin=1G` (never reclaimed,
   whatever the pressure), `MemoryLow=2G` (reclaimed only after everything
   else), `MemorySwapMax=0` (none of it in swap), `CPUWeight=500` and
   `IOWeight=500` (five times an app's share when the CPU or the disk is
   saturated), `ManagedOOMPreference=avoid` as before. `user.slice` and
   `user-.slice` carry `MemoryMin=1G` and `MemoryLow=2G` so the floor
   reaches the session (protection passes down only as far as each parent
   allows). Both protect only what the session uses; nothing is set aside
   unused, so the values cost nothing on an idle desktop.
2. **The kernel's thrashing guard:** `/sys/kernel/mm/lru_gen/min_ttl_ms`
   is 1000 (`tmpfiles.d/simurvan-mglru.conf`), the kernel documentation's
   own value for desktops: the last second's working set stays in memory,
   and when it cannot, the OOM killer stops a process instead of the
   desktop stuttering. A kernel without the multi-gen LRU skips the line.
3. **systemd-oomd reacts in 10 s** of pressure over 50% (20 s before).

## Consequences

Under memory, CPU or disk pressure from an app the desktop keeps its pages
in RAM and its share of the CPU and the disk; the app is stopped first.
`IOWeight` acts where the disk's scheduler honours weights (BFQ, or the
io.cost model); with `none` or `mq-deadline` it is inert. The login
bench (ADR 0394) measures the result.

## Tests

- `tests/memory_pressure_test.sh`: the session's floor, low, swap, CPU and
  disk weights, the parents' floor and low, min_ttl_ms, oomd's 10 s (11
  failed before, 25/25 after).
- ISO E2E (dual guest): `min_ttl_ms` reads 1000 on the installed machine.
