# Testing

How the tests are run, here and in CI, and the habits that keep them fast
and trustworthy (ADR 0382). The Rust crates have their own tests
(`cargo test --all`); this page is about the shell tests in `tests/`.

## Running them

```sh
tests/run                      # every host test, side by side
tests/run --changed            # only those a change since origin/main touches
tests/run --only 'shell_*'     # by name (a glob, with or without tests/)
tests/run --group exclusive    # only the files that run alone
tests/run --lane arch --shard 2/4   # what one CI job runs
tests/run --list ...           # print the files chosen, run nothing
tests/run --lanes-of tests/iso_test.sh
```

`tests/run` finds every `tests/*_test.sh` itself; there is no list to keep.
Each file runs in its own process, its output in a log of its own in a
fresh directory (printed at the start). Files run side by side in a pool
as wide as the machine (`--jobs N` or `SIMURVAN_TEST_JOBS`), the longest
first. A failing file never stops the others. At the end the runner prints
only the failing files' logs, then the files with skipped checks, the ten
slowest files, and the verdict. It exits 1 when any file failed, 2 for a
wrong argument. A file that runs longer than `SIMURVAN_TEST_FILE_TIMEOUT`
seconds (1200) is stopped and counts as failed.

### Only what is affected

`tests/run --changed [BASE]` diffs against `BASE` (`origin/main` unless
given), the working tree and untracked files included, and runs:

- every test file that changed;
- every test file that names a changed path, its file name, or its folder.

It is deliberately cautious: a changed path that no test names, or a change
to `tests/run`, `tests/durations.tsv`, `tests/ci/` or `ci.yml`, runs
everything. Before you push, `tests/run --changed` is the quick check; CI
still runs every file.

## Lanes: where a file can run

A file names its lanes on a line of its own within its first 40 lines:

```sh
# simurvan:lane arch
```

| Lane | Where | Which CI part runs it |
| --- | --- | --- |
| `host` (no line) | any Linux, no root, no binary | `test (host-1)`, `test (host-2)` |
| `root` | as root, with loop devices | `test (host-2)`, after its host files (`sudo tests/run --lane root`) |
| `arch` | the Arch container, as root, the binary built (`SIMURVAN_BIN`), the packages in `tests/ci/arch-packages.txt` | `test (arch-1)` … `test (arch-4)` |
| `workflow` | a step of another workflow names it | that workflow |

A file may name several (`# simurvan:lane host arch`: it runs its static
part anywhere and its binary part on Arch). A test that needs a new Arch
package adds it to `tests/ci/arch-packages.txt`.

Every check is a file. Linting (`lint_test.sh`: ShellCheck on every
script, actionlint on every workflow), the crates (`rust_test.sh`: fmt,
clippy, test; `msrv_test.sh`; `cargo_arch_test.sh` on Arch), the QML parse
(`qml_parse_test.sh`) and the live shell in a headless compositor
(`shell_live_test.sh`, and `shell_live_speed_test.sh`, which times things,
alone, and only warns on a pull request) are files like the others. A file
that also has a live mode (`menu_perf_test.sh`, `shell_idle_test.sh`,
`bar_start_test.sh`, `shell_section_types_test.sh`) runs its ordinary part in
its lane, and the live file runs the live mode.

## CI

`.github/workflows/ci.yml` (the "Tests" workflow) is one job, `test`, in
six parallel parts: `host-1` and `host-2` on the runner (each its share of
the host files, side by side, then its exclusive ones; `host-2` then the
root files), `arch-1` to `arch-4` in the Arch container. Each part is its setup (the pinned linters
and Rust on the runner; the packages, the fonts and the binary built once in
the container) and one `tests/run` line. `SIMURVAN_TEST_FILE_TIMEOUT` (600
s) stops a hung file well before the job's own limit.

## Exclusive files

```sh
# simurvan:exclusive
```

A file that times something, or holds a resource another file would want
at the same moment (a whole-machine measurement, a package installed into
the system), runs after the pool, one at a time. `--group fast` leaves
them out, `--group exclusive` runs only them. Mark a file exclusive only
for that reason: a file that collides with another in the pool because it
uses a fixed path is fixed instead (see below).

## Shards

`--shard K/N` runs part K of N. Files are dealt heaviest first, each to the
part with the least time so far, by the seconds in `tests/durations.tsv`
(a file not listed is weighed by its size, a second per 4 KiB), so the
parts end together. Every machine deals them the same way, so
`tests/run --lane arch --shard 3/4` runs locally exactly what that CI job
runs. Every file's line in a run's log ends with its time
(`  ok    tests/x_test.sh  12.3s`), so `tests/durations.tsv` is refreshed
from the logs of every part of one run, every file of it, when a file's
time changes a lot:

```sh
sed -nE 's/.* (ok|FAIL) +(tests\/[a-z0-9_]+_test\.sh)( \(exit [0-9]+\))? +([0-9]+)\.[0-9]s$/\2\t\4/p' part-*.log
```

A file in two lanes keeps the longer of its times.

## Nothing falls out

`tests/ci/coverage.py` (run by `tests/ci_lint_test.sh`) expands every
`tests/run` step of the workflows for each matrix row that runs it: the
job's and the step's `if:` are evaluated for the row, and the arguments
are read from the step's `env:` (never pasted into the shell text). It asks
`tests/run --list` which files each part runs and fails when a
`tests/*_test.sh` is in no part for one of its lanes, or in two parts of the
same lane. A condition it cannot read is a failure, not a guess; its
`--self-test` turns a part off by its `if:` and must then see files missing.

## Writing a test

- **Name it `<area>_test.sh`** and put it in `tests/`. That is all CI
  needs; add a lane line only when it cannot run on a plain host.
- **Exit non-zero when a check fails**, and print `FAIL <what>` with what
  was seen. The file's exit status is the verdict.
- **Say `SKIP <why>`** when a check cannot run here (a tool missing). A
  skip is listed, never a failure. Where CI has the tool, make the missing
  tool a failure there (as `FONTS_SHARP_NEED_FC=1` does).
- **Scratch space from `mktemp -d`**, removed by a `trap … EXIT`. Never a
  fixed path in `/tmp` or the repository: files run side by side, and two
  of them writing `/tmp/x` break each other.
- **A home of its own.** Anything that reads user state runs with `HOME`
  and the `XDG_*` directories pointed into the scratch directory.
- **Stub the world, run the real code.** Put stand-ins for `sudo`,
  `pacman`, `hyprctl`, `curl` and friends in a scratch `bin/` that log
  their arguments, put it first on `PATH`, run the real script, and check
  the log and the files it wrote.
- **No sleeps.** Don't wait for time to pass: make the clock or the stamp
  the test's own (an aged cache file, a fake `date`), or wait for the
  event itself with a bound. A timing check takes the fastest of several
  runs and is marked exclusive.
- **Assert the invariant, not the snapshot.** Check the property the test
  is named for, not whole files, so unrelated changes don't fail it.
- **Background processes are stopped** on exit, and their output goes to a
  log, never the terminal: an inherited pipe holds the runner open.
