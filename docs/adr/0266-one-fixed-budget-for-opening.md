# ADR 0266: One fixed budget for opening the menu and the panels

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0245 (the live speed check), ADR 0265
- Changes: `tests/menu_perf_test.sh`, `tests/fixtures/menu_perf_baseline.json`

## Context

The live speed check held the time from a call to the first drawn frame
of the menu and of the Wi-Fi panel to one stored CI run plus 15% (and
8 ms; the 95th percentile plus 33 ms). On the same runner, with no change
to the menu or the panels, the panel's median went 34 ms (2026-12-20),
45, 45, 49 and 45 ms (2026-12-22 and 23), and the menu's 95th percentile
47, 59, 50 and 135 ms. The search's way of scaling, a fixed CPU loop
timed on the machine, does not explain it: the loop took 12.1 ms on a
45 ms run and 11.4 ms on a 49 ms run. A margin over one run fails on
the runner, not on the code. Saman asked for a principled, uniform rule
(2026-12-23), after comparing how a similar project gates its own: one
absolute budget, the best of a few opens, scaled only by what the
machine's speed explains.

## Decision

1. **One fixed budget for the median of 20 opens: 100 ms**, the same for
   the menu and the panel (`open_budget_p50_ms` in the fixture, with its
   reason). It is twice what the runner measures and half what the
   regression this check was made for cost (the hidden window, some
   200 ms on every open), so that regression still fails and the
   runner's noise does not.
2. **The 95th percentile is said, not gated.** One open in twenty waits
   on the shared runner; it is printed beside the stored run for a
   person to read.
3. **The search keeps its calibrated budget** (ADR 0245): it is pure
   script, where a timed CPU loop does explain the machine.
4. Memory growth and the code rules are unchanged.
5. Held by a check in `tests/menu_perf_test.sh` that the live section
   gates on the budget and carries no margin over a stored run.

## Consequences

- The menu or a panel twice as slow to open as today fails, on a pull
  request (a warning, ADR 0265) and on main (a red run).
- A slowdown smaller than that is seen only in the printed numbers; the
  design targets of ADR 0245 are measured on real hardware.
