# ADR 0265: The live speed check warns on pull requests

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0245 (the menu's speed gate in CI)
- Changes: `.github/workflows/ci.yml`; new `tests/ci_live_speed_gate_test.sh`

## Context

The live speed check opens the real menu and the Wi-Fi panel 20 times in
a headless compositor on a shared GitHub runner and compares the time to
the first frame with a stored software baseline (ADR 0245). On
2026-12-22 and 2026-12-23 it failed pull requests that changed neither
the menu nor the panels: main itself measured the panel at a p50 of
45 ms against a limit of 47.1 (baseline 34 ms, +15%, 8 ms slack), so a
noisy runner tipped it over. Saman: the real test is on real hardware;
keep the review and the other checks, stop this one blocking pull
requests (2026-12-23).

## Decision

1. **On a pull request the live speed step may fail** (`continue-on-error`
   when the event is `pull_request`), and a failure is said as a warning
   on the run, so a merge is not blocked by it.
2. **On main it still fails the run.** A push to main is where the
   packages are published from (packages.yml waits on a green CI), so a
   real slowdown still holds them back and is seen.
3. **Nothing else changes**: the speed check's code rules (no blur, no
   monospace, the timed search) and every other test still block.
4. **Held by `tests/ci_live_speed_gate_test.sh`**, which reads the
   workflow: one live speed step, failing quietly only on a pull request,
   a warning when it does, and no other step allowed to fail quietly
   besides the informational offscreen start.

## Consequences

- A pull request is no longer red for a runner's noise; its speed is
  still measured and a regression is still visible as a warning.
- A real slowdown merged through a warning turns main red and stops the
  packages: it is caught one step later, never shipped. The stored
  baseline (34 ms for the panel) is older than what main measures now;
  re-recording it is a separate choice.
