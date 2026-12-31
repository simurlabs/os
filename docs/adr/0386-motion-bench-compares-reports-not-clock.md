# ADR 0386: The motion bench compares each report with itself, not with the clock

- Status: proposed
- Date: 2026-12-31
- Changes: `tools/motion-bench.sh` (`reports_state`, `changed_since`, `half`), `tests/theme_motion_test.sh`

## Context

A half of the motion bench is INVALID when a screen's report is written
during it (ADR 0363, Greptile on #421). The bench took the clock at the
half's start (`date +%s%N`) and named every report whose modification
time was later. A report written before the half could still look later:
the wall clock can be stepped back under a running program (time sync on
a VM), and a report's time and the clock are read in different ways. CI
showed it after ADR 0384 removed the start-up race: "the moving half: its
state changed during the half on eDP-1" for a report the bench had read,
complete, before that half began (Tests on #472, part host-1).

## Decision

At a half's start the bench records each report's own modification time
(`reports_state`). At its end, a report is named when it is new or its
time is not the one recorded (`changed_since STATE`). No report's time is
ever compared with the clock, so neither a clock step nor a coarse file
time can make an untouched report look rewritten. A rewrite still changes
the recorded time; a report that appears during the half is named too.

## Consequences

The INVALID verdict now means a report really was written during the
half. Tests: a report rewritten, one untouched, one whose time is an hour
ahead of the clock (named before, not now), one that appears, and the gone
or hidden screens as before.
