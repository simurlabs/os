# ADR 0384: The motion bench's screen-change test starts with a report

- Status: proposed
- Date: 2026-12-31
- Changes: `tests/theme_motion_test.sh`

## Context

`tests/theme_motion_test.sh` failed now and then on main (7e7cdf0e, and
the merge of #468 and #469): "a run whose screens change mid-half (no
report written)" ended INVALID for a state change instead of a screen
change. The check starts a stand-in shell in the background and the bench
at once. When the stand-in had not yet written its first report, the
bench's first look found no report at all, which it treats as an older
shell ("unverified") and does not wait for: it measured straight away,
and the stand-in's moving report then landed inside the half, where it
counts as the state changing. Holding the stand-in back two seconds
reproduces it every time.

## Decision

The check writes the stand-in's still report itself before either starts,
and the stand-in begins from "still". The bench's first look always finds
a report that says still, so it waits for the moving one as a real shell
makes it, however late the stand-in starts. No sleep, retry or raised
limit is added; the bench is unchanged.

## Consequences

The check no longer depends on which background process runs first.
Verified by holding the stand-in back two seconds: the old check fails,
the new one passes.
