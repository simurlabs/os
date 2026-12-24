# ADR 0313: Every panel opens within the budget

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0245 (the menu's speed budget), ADR 0246 (a panel builds its page on open), ADR 0265 (the live speed check warns on a pull request), ADR 0266 (one fixed budget for the menu and every panel)
- Changes files: `tests/menu_perf_test.sh` (part 3)

## Context

Item 7.1 of the alpha 3 plan. ADR 0266 set one budget for the time from
the call to the first drawn frame, 100 ms at the median in CI's headless
compositor, "the menu and every panel alike", but only the menu and the
Wi-Fi panel were measured. The other fifteen panels (Bluetooth, Sound,
Display, Battery, Calendar, Power, Keys, Project, Keyboard, Media,
Notifications, Updates, About, Time, Firmware) build their page on every
open too (ADR 0246), and none was held to it: a slow page would ship
unnoticed.

Measured in this sandbox (software rendering, a shared disk), 10 opens
each, the medians ran from about 75 ms (Sound, Battery, Media) to about
215 ms (Notifications) and 160 ms (Keys), against 98 ms for Wi-Fi in the
same run; a second run on a busier disk put Notifications at 732 ms and
Keys at 847 ms. These figures are this machine's, not a budget: CI's
runner is the one the budget is set on (Wi-Fi: 34 to 49 ms there).

## Decision

1. **Every panel is measured.** Part 3 of `tests/menu_perf_test.sh`
   (`MENU_PERF_LIVE=1`, CI's headless-compositor step) opens and closes
   each panel 10 times after one warm open, besides the menu and the
   Wi-Fi panel's 20, and reads the same probe (`simurvan-panel: drawn`).
2. **The list is the shell's own.** The panels come from `Ui.pages`, so a
   panel added to the shell is measured the day it is added; a check
   fails if the list cannot be read or holds fewer than 16.
3. **One budget.** Each panel's median is held to the budget of ADR 0266
   (`open_budget_p50_ms`, 100 ms), and each must draw on all 10 opens.
   Its tail is said, not gated, as for Wi-Fi.
4. **Where it fails.** In the same step as the menu's speed: on a pull
   request it warns (ADR 0265), on main it fails the run.

## Not done

- Making the slower pages faster: that waits on CI's figures, the only
  ones the budget means. A page over it there gets its own change, with
  the cause measured first.

## Tests

Part 1 checks the list is read from `Ui.pages` and the record is
indexed. Part 3, run here, measured all 16 panels and drew every open.

Not checked: CI's figures for the fifteen panels (the first run of this
change gives them); a real session on a GPU.
