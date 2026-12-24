# ADR 0305: A login gate for the AMD EPYC 9V74

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0074 (from the password to the desktop, one fast picture; its amendment "a gate per runner CPU class"), ADR 0051 (budgets per runner CPU class)
- Changes files: `tests/e2e/handoff-lib.sh`, `docs/adr/0074-from-the-password-to-the-desktop-one-fast-picture.md`; test `tests/handoff_test.sh`

## Context

The ISO E2E install job draws the desktop in software on the runner's
own CPU (`-cpu host`), so the same tree takes very different times on
different runner classes; ADR 0074 gives each class its own gate. On
2026-12-24 main's run 51566237201 (attempt 2, 64467d3, the alpha 2
release commit) ran on an AMD EPYC 9V74, a class the list did not have,
and was held to the default 4500 ms: Return to the desktop took 4636 ms.
Every other check of that boot passed. The same tree's run on an AMD
EPYC 7763 took 6218 ms (gate 6750), and on an Intel Xeon 6975P-C 3102 ms.

## Decision

The AMD EPYC 9V74 gets the gate ADR 0074's rule gives a class's first
run of a tree: 4636 ms plus 25 %, rounded up to 250 ms: **6000 ms**. It
goes down with three runs of the class under a lower number, as every
class gate does. Nothing else about the gate changes; Saman's target
stays 2 s, and this number is a measure of that runner, not a target.

## Consequences

- A run on this class is held to what this class does, not to a number
  measured on a faster one; a slower login on it (over 6000 ms) still
  fails.
- A new class still meets the 4500 ms default until its first run is
  written here.

## Tests

`tests/handoff_test.sh`: the 9V74's gate is the rule applied to 4636 ms;
4636 ms passes on its class, 6100 ms fails; every gate is written in ADR
0074 and under 7.5 s (existing checks).
