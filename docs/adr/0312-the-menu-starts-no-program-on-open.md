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
   (`MENU_PERF_EXEC=1`) starts the shell under
   `strace -f -ttt -e trace=execve`, opens and closes the menu once to warm
   it, leaves it idle for 62 s (longer than the shell's longest timer
   that starts a program, Appearance's 60 s theme tick, so every timer's
   program is in the idle sample), then opens and closes it 50 times
   through IPC. Each program started is named by its file and first two
   arguments.
2. **The idle shell is the baseline.** The shell runs programs on its own
   timers, so "none at all" would fail on chance. A program started in the
   50 opens must be one the idle shell also started; one it never ran
   fails even once (a status read on open behind a cooldown). A program
   it did run may come no more often than its idle rate over the same
   time, plus two; a program run on every open comes 50 times.
3. **The opens must be seen happening.** If strace did not record even
   the shell's own start, the check fails. All 100 IPC calls must answer,
   the shell must still run after them, and the shell must log 50 menus
   drawn (`SIMURVAN_PERF=1`), so an empty count is a measurement, never a
   shell that was not there (Greptile on #369).
4. **Its own CI step, failing on pull requests.** A count does not move
   with a shared runner's noise, so unlike the speed step (ADR 0265) it is
   not `continue-on-error`.

## Tests

The step itself, run here: on main, 0 programs in 50 opens. With one
`Quickshell.execDetached(["true"])` added to the menu's open (a copy of
the shell, `MENU_PERF_SHELL`), it fails: `true x50 (idle x0)`. With it
on the 10th open only, it fails: `true x1 (idle x0)` (it passed before the
Greptile fix). With the menu's IPC open made to do nothing, it fails: no
menu drawn in 50 opens (it passed before, on an empty count). Part 1
checks CI runs it in a step of its own; the record is indexed.

Not checked: a real session (in headless sway there is no Wi-Fi, no
Bluetooth and no compositor IPC, so programs started only there are not
seen).
