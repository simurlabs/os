# 0407. Every room says its speed, on a pass too

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0245 (the menu's speed budget), ADR 0265 (the live speed check warns on pull requests), ADR 0404 (the Themes room), ADR 0405 (the wallpaper changer)

## Context

The live speed check (`tests/shell_live_speed_test.sh`) timed the menu and
the Themes room from the call to their first frame, but its numbers were
seen only when it failed: the test runner prints a file's log only when
the file fails, and replays only GitHub's annotations (`::notice`,
`::warning`, `::error`) from the files that pass. A speed claim then rests
on a run nobody could read. The wallpaper changer (ADR 0405) had a probe
(`PerfProbe`, name `wallpapers`) that no test read.

## Decision

1. **The wallpaper changer is timed like the Themes room:** 10 opens
   through `qs ipc call shell wallpapers`, open to first frame by the same
   rule (`opens_stats`: the upper middle sample, the nearest-rank 95th
   percentile), its median held to the same budget (100 ms), its tail
   said, not gated.
2. **Each room's numbers reach the caller:** the menu's live run writes
   `NAME N P50 P95` for the menu, the Themes room and the wallpaper
   changer to the file `MENU_PERF_ROOMS` names.
3. **Said on every run:** `shell_live_speed_test.sh` prints one line per
   room (`speed: the menu: open to first frame p50 41 ms, p95 57 ms over
   20 opens`; `no frame drawn` for a room that drew none) and one
   `::notice title=Open to first frame::` with all three, which the test
   runner replays on a pass. No file of rooms means the run never got as
   far as timing one: a failure, like a missing record of QML errors
   (ADR 0359).

## Consequences

Every pull request and every main run shows the three rooms' medians and
tails on its checks page, so a speed change is argued from numbers. The
wallpaper changer's median is gated like every other room's: on a pull
request over its budget it warns (ADR 0265); on main it fails.

## Tests

- `tests/ci_live_speed_gate_test.sh` runs `shell_live_speed_test.sh` for
  real beside stand-ins for the two live runs: a pass says each room and
  the notice, a slow pull request still says them and warns, a room that
  drew nothing says so, no rooms file fails (7 failed before, 0 after);
  and the menu's live run measures the wallpaper changer.
- The live numbers themselves: the Arch test lane's run of
  `shell_live_speed_test.sh` on this pull request.
