# ADR 0385: An ISO E2E run a later published commit supersedes is not run

- Status: proposed
- Date: 2026-12-31
- Changes: `.github/workflows/iso-e2e.yml` (install, migrate), `packaging/channel-lock.sh` (`superseded`), `tests/promote_test.sh`

## Context

ISO E2E runs for every push to main and takes over an hour. Its install
job freezes the testing channel when the job starts, and the migrate job
reads it live. When a later commit merges and publishes while a run waits
or builds, testing serves that later simurvan: the guest's real update
installs it over the one under test, and the run fails "simurvan under
test replaced" and "update during the move" (main 5683a09a, whose run took
27455bf4). Every merge within an hour of another turned the older run red
for nothing about its own code, which hid real failures.

## Decision

Before its test, each of the two jobs asks `channel-lock.sh superseded DB
COUNT` whether testing serves a simurvan built from more commits than
this one (pkgver `...rN.gHASH` counts main's commits). If so the job says
so in a notice and does not run its test: the later commit's own run tests
it, with this commit in its history. A run started by hand always runs.

## Consequences

- A red ISO E2E on main is about the commit it names.
- The last commit of a burst of merges is always tested in full.
- A commit whose run is skipped is covered only through the later run.
