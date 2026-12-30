# 0013. The stable channel: a lock file, promoted bytes, a time gate

- Status: accepted; the weekly cut and the time gate give way to named release candidates in [0375](0375-release-candidates-by-name.md)
- Date: 2026-11-29
- Refines: [0004](0004-own-package-repo.md) (channels),
  [0012](0012-dated-arch-snapshots.md) (one snapshot date, not one per channel)

## Context
ADR 0004 promised a `stable` channel that only gets what spent at least a
week in `testing` after passing CI. Three ways to get there fail:

- **Rebuild for stable.** Two builds of one commit are two different files;
  what users run would not be what was tested.
- **Copy whatever testing has after 7 days.** testing publishes on every
  merge to main and drops the version it replaces, so on a busy week no
  build stays a week, and the one that does is gone before it is copied.
- **A person uploads by hand.** Not repeatable, not reviewable.

## Decision
Stable is a **declared state in git, reconciled by CI**:

1. **Cut.** The Promote workflow (weekly, or by hand) takes the set of
   packages testing serves at that moment, stores the exact files and their
   signatures in the `candidates` release of the package repository (a
   store, not a pacman channel; file names carry the version, so nothing
   there is ever overwritten), and opens a pull request that writes
   `packaging/channels/stable.lock`: one line per package, file name and
   SHA-256, and `soak_until` = cut time + 7 days.
2. **Review.** Merging that pull request is the decision to ship it. The
   lock is checked in the pull request: every file exists in `candidates`,
   matches its SHA-256 and its signature, one file per package, every
   version at least the one stable has (stable never goes back), and the
   snapshot date not older than stable's.
3. **Reconcile.** The Promote workflow runs daily and on every change to
   the lock on main. When `soak_until` has passed and stable differs from
   the lock, it downloads the locked files from `candidates`, checks them
   again, and publishes **exactly** them to stable: a new database holding
   only the locked packages, packages uploaded before the database,
   anything else removed. Merging before the week is over is safe; stable
   waits until `soak_until`.

- The same bytes, and the same signatures, testing served are what stable
  serves. Nothing is built for stable.
- `simurvan-snapshot` is no longer built per channel: it carries the one
  date in `packaging/snapshot.conf` (testing's), and stable gets a date by
  promoting the package that carries it. One mechanism for everything.
- Reverting the lock commit is the rollback: the reconciler publishes the
  previous set (forward-only applies to cuts, not to a revert).

## Consequences
- What stable serves is always a file in git, reviewed in a pull request,
  with checksums; the reconciler can be re-run any time with the same
  result.
- A fix reaches stable a week after its cut at the earliest; an urgent
  one is a cut with a shorter `soak_until`, visible in the pull request.
- New installs stay on testing (repo.conf `REPO_CHANNEL`) until stable has
  been reconciled once and an ISO end-to-end test installed from it.
- The `candidates` release grows by one set per cut; pruning sets older
  than the stable lock's is a later change.
