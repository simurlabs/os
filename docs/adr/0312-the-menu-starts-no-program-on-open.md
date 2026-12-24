# ADR 0312: The menu starts no program on open

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0245 (the menu's speed budget), ADR 0265 (the live speed check warns on a pull request), ADR 0266 (one fixed budget for the first frame)
- Changes files: `tests/menu_perf_test.sh` (part 4), `.github/workflows/ci.yml` (its own step)

## Context

Item 3.5 of the alpha 3 plan: opening the menu must start no process. A
program started on open costs a fork and an exec on every SUPER+Space
(milliseconds on a slow machine, more under load), and it is easy to add
without noticing: a status read in an `onVisibleChanged`, a
`Process { running: open }`.

Measured first, on main bc78e1f1, in headless sway with the real shell
under `strace -f -e trace=execve`: 10 opens and closes started no program
at all; the idle shell started two on its own timers in 14 s (the
Bluetooth agent retried, a Do not disturb read). So nothing needs fixing
today; what is missing is a gate that keeps it so. The first-frame timing
of ADR 0266 does not catch it: a detached program does not delay the
frame, and that check only warns on a pull request (ADR 0265).

## Decision

1. **A count, not a time.** `tests/menu_perf_test.sh` part 4
   (`MENU_PERF_EXEC=1`) runs the shell under
   `strace -f -ttt -e trace=execve` and names each program it starts by
   its file and first two arguments, timed from the shell's own start.
2. **The same shell left alone is the baseline.** The shell runs
   programs on its own timers: a status read, the Bluetooth agent retried
   with a growing wait, the update check two minutes after start
   (`Updates.qml`). A sample taken while idle and compared with a later
   sample of opens fails on these by chance (Greptile on #369: the update
   check fell only in the opens). So the shell runs twice on one
   schedule: run "opens" opens it once to warm it, then opens and closes
   the menu 50 times over IPC; run "control" opens it once and is left
   alone for the same span since its start. The timers keep one clock in
   both runs, so what the opens start is what run "opens" has over run
   "control". Any program run "opens" starts more often than run
   "control" did in the same span (widened 2 s each side for the two
   runs' drift) fails, even once: a program run on every open comes 50
   times, one run once behind a cooldown comes once. The measured span
   begins 3 s after the warm open, and the control's widened span never
   reaches back into its own warm open: a read on open behind a 30 s
   cooldown runs at the warm open in both shells, and counted in the
   control it hid the one a later open started (Greptile on #369).
3. **The opens must be seen happening.** If strace did not record even
   the shell's own start, the check fails. All 100 IPC calls must answer,
   the shell must still run after them, and the shell must log 50 menus
   drawn (`SIMURVAN_PERF=1`), so an empty count is a measurement, never a
   shell that was not there (Greptile on #369).
4. **Its own CI step, failing on pull requests.** A count does not move
   with a shared runner's noise, so unlike the speed step (ADR 0265) it is
   not `continue-on-error`.

## Tests

The step itself, run here, each on a copy of the shell
(`MENU_PERF_SHELL`):

- main: 0 programs in 50 opens (control 0): passes.
- `Quickshell.execDetached(["true"])` on every open: fails, `true x50`.
- The same on the 10th open only: fails, `true x1 (control x0)` (an
  allowance of two would have passed it).
- The menu's IPC open made to do nothing: fails, no menu drawn in 50
  opens (an empty count passed before).
- A program started on open behind a 30 s cooldown: fails,
  `true x1 (control x0)` (it passed while the control counted its warm
  open, `1 (control 1)`).
- A program started by the shell's own one-shot timer 30 s after start,
  inside the opens: passes, `1 (control 1)` (a sample taken while idle
  failed it).

Part 1 checks CI runs it in a step of its own; the record is indexed.

Not checked: a real session (in headless sway there is no Wi-Fi, no
Bluetooth and no compositor IPC, so programs started only there are not
seen).
