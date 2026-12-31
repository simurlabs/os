# ADR 0382: One test runner, files side by side, CI in parallel parts

- Status: proposed
- Date: 2026-12-31
- Changes: `tests/run` (new), `tests/durations.tsv` (new), `tests/ci/arch-packages.txt` (new), `.github/workflows/ci.yml`, `tests/ci_lint_test.sh`, `docs/TESTING.md` (new); a `# simurvan:lane` or `# simurvan:exclusive` line in the tests that need one

## Context

CI ran the shell tests as one hand-written step per file: about 160 in
the Shell job and about 60 more in the Arch job, one after the other. The
Arch job took 37 to 39 minutes and the signed repository's job 15, so a
pull request waited about 40 minutes for its checks. Three things made it
worse than slow:

- **The first failure hid the rest.** A step that fails ends its job, so
  one flaky file (a timing check on a busy runner) skipped the hundred
  files after it, and the run said nothing about them.
- **The list had to be kept by hand.** A new test was a new step, and
  a test file that no step named proved nothing until a check of the
  workflow caught it.
- **Locally there was no one way to run them.** Running "the tests" meant
  copying lines out of the workflow.

## Decision

1. **One runner, `tests/run`.** It finds every `tests/*_test.sh` itself.
   Each file runs in its own process with its output in a log of its own
   (a fresh `mktemp -d`); files run side by side in a pool as wide as the
   machine (`nproc`, or `--jobs`/`SIMURVAN_TEST_JOBS`), the longest first.
   A failing file never stops the others. At the end only the failing
   files' logs are printed, then the files with skipped checks, the ten
   slowest and the verdict; the exit status is 1 when any file failed. A
   file that runs past `SIMURVAN_TEST_FILE_TIMEOUT` (20 minutes; CI sets 10, well under each job's own limit) is stopped and
   counts as failed.
2. **Lanes say where a file can run**, from a `# simurvan:lane` line near
   its top: `host` (the default: no root, no binary), `root` (loop devices
   as root), `arch` (the Arch container with the binary and
   `tests/ci/arch-packages.txt`), and `workflow` (run by another
   workflow's step). A file may name more than one.
3. **Exclusive files run alone.** A file that times something, or wants
   the machine to itself, has `# simurvan:exclusive` and runs after the
   pool, one at a time. `--group fast|exclusive|all` picks either half.
4. **Shards.** `--shard K/N` gives part K of N. The files are dealt
   heaviest first, each to the part with the least time so far, by the
   seconds recorded in `tests/durations.tsv` (a file not there is weighed
   by its size), so the parts end together. Locally and in CI the same
   arguments choose the same files.
5. **Only what a change touches.** `--changed [BASE]` (origin/main by
   default) runs the test files that changed and the files that name a
   changed path, its file name or its folder; a path no test names, or a
   change to the runner or the workflow, runs everything.
6. **CI is one job in parallel parts.** Every check is a file, linting
   and the crates included (`lint_test.sh`, `rust_test.sh`,
   `msrv_test.sh`, `cargo_arch_test.sh`, `qml_parse_test.sh`,
   `shell_live_test.sh`, `shell_live_speed_test.sh`). The "Tests" workflow
   has one job, `test`, run as six parts: `host-1` and `host-2` (the host
   files, each part's exclusive ones after its pool; `host-2` then the
   root files as root), and `arch-1` to `arch-4` (the Arch container: one
   transaction of packages, the binary built once with a cache, the Arch
   files two at a time). The lanes repo and qml are folded into arch.
   (First eight parts, `fast-1`, `fast-2`, `exclusive` and `arch-1` to
   `arch-5`; six since the slowest part was brought under ten minutes:
   a file's time on each line of the log, every file's time refreshed,
   and `aarch64_snapshot_test.sh` no longer waiting on network retries
   for a local file it means to be missing.)
7. **Nothing falls out.** `tests/ci/coverage.py` (in `ci_lint_test.sh`)
   evaluates each part's `if:` per matrix row, asks `tests/run --list` what
   it runs, and fails when a `tests/*_test.sh` is in no part of one of its
   lanes, or in two.

## Consequences

- A pull request's checks finish in the time of the slowest part instead
  of the sum of every file; a red file no longer hides the others, and
  its log is the one printed.
- A new test needs only its name; a test that needs the Arch container,
  root or a quiet machine says so in one line in its own file.
- The check names changed: `test (…)` checks replace the seven jobs of
  the old CI workflow, now six: `test (host-1)`, `test (host-2)` and
  `test (arch-1)` to `test (arch-4)`; branch protection must name them.
  The workflow is now "Tests", and Packages starts after it.
- A test that greps `ci.yml` for its own step now asks `tests/run
  --lanes-of` for its lane; `ci_lint_test.sh` holds that every lane is run.
