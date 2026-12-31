# ADR 0383: Release branches feed rc; stable is rc's bytes

- Status: proposed
- Date: 2026-12-31
- Supersedes: the rc lock of ADR 0375 (rc was a hand-cut copy of testing)
- Changes: `.github/workflows/packages.yml`, `.github/workflows/promote.yml`, `.github/workflows/ci.yml`, `packaging/channel-lock.sh`, `docs/CHANNELS.md` (new), `docs/RELEASING.md`, `packaging/channels/README.md`, `tests/promote_test.sh`, `tests/commit_published_test.sh`, `tests/dispatch_checks_test.sh`, `tests/repo_audit_test.sh`

## Context

Three channels exist on machines (ADR 0374): Edge, Release candidate and
Stable. Edge is every green push to main. Release candidate was a copy of
testing cut by hand under a version, kept in `rc.lock`; Stable the same
files, released from that lock. That made a candidate a snapshot of main:
a fix for the candidate had to land on main, with every other change made
since, and be cut again. Saman wants a release to work like a release
branch: `release/1.2` is what Release candidate users run, fixes go there,
and when he releases, Stable gets exactly those bytes.

The rules he set: no publish from a red run, nothing frozen silently,
nothing going back a version, the files a channel served never change
their bytes, and few moving parts. Each new file must justify itself.

## Decision

1. **Edge is main, Release candidate is the newest `release/X.Y`.** The
   Packages workflow runs after green tests on main or on `release/**` and
   publishes to the channel `channel-lock.sh feed BRANCH VERSION` names:
   `main` → `testing`, `release/X.Y` → `rc`. A release branch must build
   its own line (Cargo.toml `X.Y.Z-rc.N` or `X.Y.Z`); any other branch or
   version feeds nothing and the build stops with the reason. rc is a
   repository like testing: each green push adds its packages, signed,
   with publish-github.sh's own guards (no step back, immutable file names,
   database last).
2. **An older line never takes rc from a newer one.** A push to
   `release/0.2` while rc serves 0.3 is skipped with a notice
   (`channel-lock.sh behind`), never published and never red.
3. **Stable is rc's bytes.** Promote's *release* (version `X.Y.Z`) copies
   rc's current files and signatures into the candidates store and opens a
   pull request whose `stable.lock` names them. `cut` takes only `stable`
   and only a final version, and `verify` holds simurvan to it, so a
   release is always the final version rc served first. Merging is the
   release; reconcile publishes the locked files to stable, unchanged.
4. **One button starts a line.** Promote's *branch* (version `X.Y`) makes
   `release/X.Y` from main with Cargo.toml and Cargo.lock at `X.Y.0-rc.1`
   (`channel-lock.sh start`, which refuses a version not newer than
   main's) and starts its tests; green, rc serves it.
5. **No rc lock.** `rc.lock`, the *candidate* action and `channel-lock.sh
   release` are gone. Nothing new is added: the logic lives in the one
   script that already owned channels, and the two workflows that already
   published.
6. **rc's publish runs in the `testing` environment.** A job started by
   `workflow_run` deploys from the default branch whatever commit it
   checks out, so a `release/*` environment rule could never admit it;
   the workflow that signs is main's copy, as for Edge. No new
   environment or secret.
7. **One name and version is one file everywhere.** The build lists
   (`channel-lock.sh reuse`) every file testing serves at the version this
   checkout's recipe builds and does not build those; rc's publish
   (`channel-lock.sh take`) downloads exactly that list, with testing's
   signature, and stops if testing no longer has one,
   each checked against the repository key, and drops this run's build of
   that package; the build skips such optional packages entirely. So a
   release never locks a rebuild under a name candidates already holds,
   and the hardware kernels, built on main only, reach rc and stable.
8. **The lock check skips release branches.** `tests/channel_lock_test.sh`
   compares the stable lock with main's; a push to a release branch, or a
   pull request into one, keeps the lock it was cut with, so it is not
   read as a step back. A pull request into main is always checked,
   whatever branch it comes from.
9. **Nonfree, the hardware kernel builds and the repository audit stay
   main's** (testing only); rc reaches the kernels through decision 7.

## Consequences

- A candidate is a commit Saman can read: fixes are pull requests to
  `release/X.Y`, and rc users get each one when its tests pass.
- Stable cannot ship something rc did not serve: the lock is cut from rc's
  database, verified against its signatures, held to the final version.
- Main moves on independently; after starting a line, main's Cargo.toml
  goes to the next alpha by an ordinary pull request.
- Patch releases of an older line while a newer one is in rc are not
  served to rc (decision 2); they ship by moving the fix to the newer line.

## Not done

- No automatic undo or health check after an update here; that is the
  machine side, a separate change.
