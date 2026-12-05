# 0037. Pull request checks build a fast ISO; releases keep the small one

- Status: accepted
- Date: 2026-12-03

## Context

A pull request that touched the system took about 37 minutes of checks
(PR #104, run 47072889356): 18 minutes to build the ISO, then 19 minutes
for the job that installs it and boots the installed system twelve times.
Most of the build was compression for size: the system image packed with
`zstd -19` took 543 s and the live root's squashfs in xz about 4 minutes.
That size matters for one thing, GitHub's 2 GiB limit on a release file
(ADR 0027); nothing a pull request checks depends on it. The twelve boots
ran one after another, although the real kernel update (boots 8 to 12)
needs only a fresh install, not the canary updates before it.

## Decision

1. **Two compression profiles, chosen explicitly** (`iso/compression.sh`).
   *release*: the live root in xz with the x86 filter, the system image in
   `zstd -19`; the default of `iso/build.sh`. *fast*: both in zstd at level
   6, with the image's long window (`--long=27`) unchanged, since the
   installer reads it. The files on the ISO, its initramfs, its manifest
   and every check `iso/build.sh` makes are the same in both.
2. **Only a pull request builds fast.** ISO E2E sets
   `SIMURVAN_ISO_COMPRESSION` to fast for `pull_request` and release for
   everything else; the release workflow (`iso.yml`) names release itself.
3. **A fast ISO can never be released.** `iso/build.sh` refuses fast with a
   signing key or on a tag; it writes `simurvan/build-profile` onto the
   medium, under the signed manifest, and checks after the build that the
   live root is compressed as that file says. `packaging/release-iso.sh`
   signs and publishes only an ISO whose build profile, as named by its
   signed manifest, says release; `iso.yml` checks it again after the
   build. A fast ISO is checked against 2900 MiB (the medium test's 3 GiB
   stick) instead of 2 GiB.
4. **Release compression is still tested end to end.** ISO E2E also runs
   on every merge to main, building release, and by hand.
5. **The installed system's boots run as two chains side by side**, each on
   its own qcow2 copy-on-write layer over one install: canary (boots 1 to
   8, ending with doctor clean after the whole canary history) and kernel
   (the fresh install's first boot sets up the previous linux, then boots
   9 to 12). The chain reaches the guest as a systemd credential. Every VM
   has a time limit: 1200 s for the install, 900 s for a first boot, 480 s
   for any other.
6. **The four tests that only boot the live ISO share one job**, one runner
   and one download of the ISO; each is its own step and runs even when
   one before it failed.
7. **Caches only where a key pins the input:** cargo's downloads and
   dependency builds by `Cargo.lock` and the Arch snapshot; a Quickshell
   built in the job by its PKGBUILD and the snapshot; pacman's cache as
   before (every package's signature is still checked).
8. **Retries only for network flakes** (`tests/ci/net-retry.sh`): a
   mirror's 404, a timeout, a refused or reset connection; at most a few
   attempts, each a warning; never for a signature or integrity error.
9. **Every ISO E2E run writes its speed to its job summary**: each job's
   wall time, every VM's seconds, the ISO's size and compression, and every
   workflow on the commit. No comment is posted.

## Measured

PR #104 (run 47072889356) before, this change's first run (47084226429,
every cache cold) after:

| | before | after |
|---|---|---|
| Build the ISO (job) | 18:24 | 8:21 |
| `iso/build.sh` | 1013 s | 289 s |
| system image packing | 543 s (`zstd -19`) | 12 s (`zstd -6`) |
| live root (squashfs) | about 4 min, 1073 MB (xz) | under 1 min, 1148 MB (zstd) |
| system image | 605 MB | 710 MB |
| ISO | 1942 MB | 2131 MB (2032 MiB) |
| install VM / the installer's own count | 498 s / 128 s | 419 s / 88 s |
| boots after the install | 12 in a row, about 560 s | canary 377 s and kernel 157 s side by side |
| Install job | 18:57 | 15:09 |
| live-ISO tests | 4 jobs, 4 downloads | 1 job, 10:38 |
| whole pull request | about 37 min | 23:43 |

The live initramfs is unchanged: 50,177,215 bytes.

## Consequences

- The fast ISO is larger than a release one and is never published.
- A pull request no longer proves the release ISO's exact bytes; main does,
  after the merge, and a red run there is fixed before a release.
- The kernel update is proven on a fresh install, not after the canary
  history; that history still ends in a full doctor check (boot 8).
- The ISO E2E path filter now names every crate, `themes/` and `config/`,
  which simurvan is built from; before, a change there skipped it.

## Amendment (2026-12-04): budgets for the install and the time to the shell

The speed summary showed the install's and the login's times; nothing
failed when they grew. Like `LIVE_INITRAMFS_BUDGET` in `iso/build.sh` (ADR
0035), two measures now have budgets, in `tests/ci/speed-summary.py`:

| Measure | Measured | Budget |
|---|---|---|
| The installer's own count of a whole install, install job | 65 to 134 s over the 30 runs before this (median 103 s) | `INSTALL_BUDGET_S` = 150 |
| Login to the shell's layers, boot 1 | 25 to 29 s until ADR 0036's amendment of 2026-12-04, about 2.5 s without the 25 s wait | `LOGIN_SHELL_BUDGET_MS` = 6000 |

- The summary shows each measure against its budget. A measure over it
  makes the summary exit 3 after writing its tables, and the Speed summary
  job fails with an error line naming the measure; a summary that cannot be
  written stays a warning, as before. A measure that was not taken (its job
  did not run or left no timings) is shown as not checked: the job that
  should have taken it has failed already.
- The install budget is set by the runners' spread, not by a goal: 150 s
  sits 12 % over the slowest of those 30 runs. It does not bring the
  install near the 90 s the ISO comparison proposed; that needs the
  install itself to be faster, and the budget is lowered with it.
- The login budget is more than twice the measure, which the runners'
  spread needs, and far under one D-Bus timeout (25 s) or a restart by the
  shell's watchdog (30 s), the faults it is there to catch.
- Raising a budget needs the measure that made it necessary, written here.
- `tests/speed_summary_test.sh` covers both measures on, over (exit 3 and
  the error line, tables still written) and not taken.

## Amendment (2026-12-05): the runner's CPU, and the kernels cached

The install job's time on one tree varied by more than a minute with the
runner: its VMs run on the host's CPU (`-cpu host`), and the same code took
897 s on an Intel Xeon 6975P-C and 1044 s on an AMD EPYC 7763; Arch's
linux download (`fetch-kernels.sh`) took 29 s on one run and 114 s on
another of the same tree.

- The install job logs the runner's CPU (step "The runner's CPU",
  `tests/ci/host-cpu.sh`), and `iso-x86_64.sh` writes it as the first row
  of `timings.tsv`: `cpu`, its class (the model without marks, core count
  and clock), the logical CPUs, the model. Its second field is never a
  number, so a reader of VM rows passes over it. The speed summary names
  the class above the VM table and on the chains line; runs are compared
  only within one class. The budgets are unchanged: they already hold
  the slowest class.
- The two linux packages and their signatures are kept in `actions/cache`,
  keyed by `packaging/snapshot.conf` and `fetch-kernels.sh`, saved only on
  a miss and only after the fetch passed. A hit saves the download, never
  a check: `core.db` and the archive's list are downloaded every run, the
  release is checked against `core.db`'s sha256 on both paths, every
  cached file against the `SHA256SUMS` it was saved with, and a cached
  file that fails either is dropped and downloaded again. The guest
  checks the signatures with Arch's keyring as before.
- `tests/iso_e2e_speed_test.sh` checks the workflow's cache steps and key,
  `fetch-kernels.sh` against a stand-in archive (miss, hit, a damaged and a
  poisoned cache, a wrong archive) and the CPU row;
  `tests/speed_summary_test.sh` reads it.

## Amendment (2026-12-05): the install's budget moved to the installer's clock

The install measure of the amendment of 2026-12-04 was the guest
script's `date +%s` around the install, test waits included. [ADR
0051](0051-the-install-in-ninety-seconds-held-in-ci.md) replaces it by
what the installer's own monotonic clock says the person waited (the
install and letting go of the disk), held to 90 s in the install job
itself; the speed summary shows that measure against the same budget,
read from `tests/ci/install_budget.py`. The login budget is unchanged.
