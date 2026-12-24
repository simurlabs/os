# ADR 0307: Packages builds and publishes a commit once

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0144 (signing only in the publish job), audit SH-15 (queued publish group), audit RX-CI-1 (published files never change)
- Changes files: `packaging/commit-published.sh` (new), `packaging/publish-github.sh` (`PUBLISH_COMMIT`), `.github/workflows/packages.yml`, tests `tests/commit_published_test.sh` and `tests/publish_github_test.sh` (in CI)

## Context

On 2026-12-23 Packages went red four times (8e3ecc90, 7b07a674,
f964436d, 1899e66c), each time in "Publish to testing" with
`simurvan-…g<commit>-1-x86_64.pkg.tar.zst is already published with other
contents: bump its pkgrel (or pkgver)`. Each of those commits had two
Packages runs: a manual `workflow_dispatch` and the `workflow_run` that
CI's success started. The first published the commit; the second rebuilt
it (not the same bytes) and `publish-github.sh` refused, rightly: a
published file must never change.

## Decision

- `[simurvan]`'s version names its commit (`<version>.r<count>.g<8 hex>`).
  `packaging/commit-published.sh DB SHA` finds that package in a pacman
  database (exit 0), says it is not there (1), or that the database cannot
  be read (2).
- The build asks it against testing's database before building: a commit
  already published builds nothing and uploads nothing (a notice says
  why). This read is the public link, which can be minutes old, so it is
  only a saving, never the guard.
- The publish job still runs for such a commit, but downloads, checks,
  signs and publishes nothing: only the Codeberg copy runs. A run after
  a copy that failed (GitHub updated, Codeberg not) brings the mirror up
  to date; the copy is byte for byte and does nothing when it matches.
- The guard is inside `publish-github.sh`, in the `packages-publish`
  group: given `PUBLISH_COMMIT`, after it reads the current database
  through the API by its asset id (never the public link) and checks its
  signature, it asks `commit-published.sh`. When the commit is there,
  another run published it: a notice, nothing uploaded, a good end. Two
  runs that both built before either published can no longer fail.
- An unreadable database is never read as "not published": the build
  stops as before on anything but 200 or 404, and an answer of 2 inside
  `publish-github.sh` stops the publish.

## Consequences

- No more red Packages for a commit that is in testing; an hour of build
  saved for each duplicate run.
- Nothing about what gets published, signed or trusted changes; the
  never-other-bytes rule stays the last word.
- `tests/commit_published_test.sh` holds the script's answers and the
  workflow's use of it.
