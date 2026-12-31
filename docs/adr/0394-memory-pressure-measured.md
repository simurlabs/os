# ADR 0394: Memory pressure, measured on a real desktop

- Status: proposed
- Date: 2026-12-31
- Follows: ADR 0393 (an app goes, never the desktop), which had no
  numbers.

## Decision

`tests/e2e/pressure.sh USER [LIMIT_S]` puts a logged-in Hyprland desktop
under memory pressure and says what happened, as one line:

- an app that keeps taking memory zram cannot shrink (16 MiB of random
  bytes a step, kept) is started where apps run: a scope under the
  person's `app.slice`, the standard `systemd-run --user --scope` way;
- the desktop is asked `hyprctl version` back to back (no sleep) before
  the app (20 round trips) and the whole time it runs;
- it reports how long until the app was gone, who stopped it (systemd-oomd
  by its journal line naming the scope, the kernel by its oom-kill line
  naming the scope's cgroup, or nobody within the limit, when the script
  stops it), whether Hyprland and the shell are the same processes after,
  the round trips' median, 95th percentile and worst, and the most memory
  the app held.

The login bench runs it on every boot, after the timed login (never while
the login is timed), at most 120 s, and its numbers go into the bench's
table beside the login times, so two builds benched together (one before
ADR 0393, one after) are compared on the same runner, n boots each, with
the bench's noise interval. The script is self-contained and runs on any
systemd machine with Hyprland, so the same measure can be taken on other
installs on the same hardware.

No cap gates CI yet: caps come from the first measured runs, not before.

## Tests

`tests/bench_test.sh`: the percentile and worst arithmetic, the reading of
who stopped the app (oomd's line, the kernel's oom-kill line, another
cgroup's kill not counted), no sleep, the app in an app.slice scope, the
guest running it only after its E2E-BENCH line, the live ISO fetching and
installing it, the runner serving it and reading its line, the stats
naming its rows (15 failed before, 36/36 after; review round 1: stalls counted as 10000 ms and never dropped, who stopped the app and the desktop after counted per side rather than a median of codes, memory.peak named a sampled lower bound: 5 failed before, 41/41 after).
