# ADR 0385: ISO E2E on main: every push, the newest run stands

- Status: proposed
- Date: 2026-12-31
- Changes: `.github/workflows/iso-e2e.yml` (push trigger, concurrency, install and migrate jobs), `packaging/channel-lock.sh` (`superseded`), `tests/promote_test.sh`, `tests/full_ci_label_test.sh`
- Supersedes for ISO E2E: ADR 0244's same paths for push and pull request, and its "only a pull request's earlier run is cancelled"

## Context

ISO E2E ran for pushes to main that touched the ISO's inputs, one run
after another, each over an hour. Every push to main, docs-only too,
publishes a new simurvan to testing once its tests pass (its version
counts main's commits). A run still going when a later commit published
had its guest's real update install that later simurvan over the one
under test, and failed "simurvan under test replaced" and "update during
the move" (main 5683a09a, whose run took 27455bf4). Any two merges within
about an hour turned the older run red for code that was not its own,
and hid real failures.

## Decision

1. **Every push to main starts ISO E2E**, whatever it changed: the newest
   push is the one whose simurvan testing will serve.
2. **A push to main cancels the run before it** (`cancel-in-progress` for
   main as for pull requests). The later push's run starts before its
   publish can happen (Tests run first), so an earlier run never meets a
   later simurvan; the newest run tests the newest commit, with every
   earlier one in its history. A run by hand has a group of its own: no
   push cancels it, and it cancels no push's run.
3. **A run that still finds a later simurvan in testing stops, saying
   why** (`channel-lock.sh superseded DB COUNT`, before the install and
   migrate tests), instead of failing with misleading checks. A run by
   hand is not asked.

## Consequences

- A red ISO E2E on main is about the commit it names; a cancelled one was
  superseded by a run that tests it.
- Docs-only pushes cost an ISO E2E run; the price of knowing the newest
  commit is always tested.
