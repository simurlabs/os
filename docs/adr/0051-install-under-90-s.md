# 0051. The install under 90 s: the keyring beside the boot images, the image written at zstd level 1, a budget per runner CPU class

- Status: proposed (2026-12-06); release step R3 "install under 90 s" (measure, speed, cap)
- Date: 2026-12-06
- Builds on: [0039](0039-faster-install-measured-per-step.md) (every step and command timed; the floor of the design), [0037](0037-fast-pull-request-builds-release-compression.md) and its amendment of 2026-12-05 (the runner's CPU in `timings.tsv`), [0027](0027-image-install-rescue-and-verified-boot.md) (the image on the medium)
- Amends: [0037](0037-fast-pull-request-builds-release-compression.md)'s amendment of 2026-12-04 (one install budget, 150 s, for every runner) and [0039](0039-faster-install-measured-per-step.md)'s consequence "`INSTALL_BUDGET_S` stays 150 s": the budget is now per runner CPU class, none over 90 s (decision 4)

## Context

Release step R3 (Saman, 2026-12-06): the install under 90 s; first measure
each step, then speed the slowest, then a CI cap so it never gets slow
again. ADR 0039 timed every step and command. What it gives, from the
last 13 ISO E2E install jobs with a CPU row (runs 47513772777 to
47541215418; the install job's VM has 2 vCPUs and 4 GiB, unencrypted):

| CPU class | runs | steps, s | step 7 Install the base system | step 10 Add Simurvan | `pacman-key` | the installer's count (E2E), s |
|---|---|---|---|---|---|---|
| Intel Xeon 6975P-C | 3 | 46.5 to 52.9 | 25.9 to 32.1 | 14.6 to 14.8 | 4 to 8 | 57 to 63 |
| Intel Xeon Platinum 8370C | 1 | 54.2 | 32.3 | 14.9 | 9 | 63 |
| Intel Xeon Platinum 8573C | 1 | 59.2 | 34.6 | 16.1 | 6 | 68 |
| AMD EPYC 9V45 | 2 | 56.6 to 58.8 | 31.1 to 33.5 | 17.2 to 17.6 | 7 | 66 to 68 |
| AMD EPYC 9V74 | 4 | 60.6 to 64.0 | 34.9 to 37.1 | 17.9 to 19.2 | 5 to 10 | 70 to 73 |
| AMD EPYC 7763 | 2 | 72.1 to 73.8 | 41.7 to 42.3 | 22.1 to 24.0 | 7 to 8 | 83 to 84 |

The rest of the steps together take 6 to 9 s. Three things take nearly all
of the time, on every class:

1. **The archive into btrfs** (step 7): 22 to 35 s. zstd decodes the
   image, tar writes it, btrfs compresses every 128 KiB again with zstd
   level 3, and beside it the live system's 1466 MiB are read from
   squashfs and checked against their SHA-256. Two processors, all busy.
2. **The boot images** (`mkinitcpio -P`, step 10): 14 to 24 s. ADR 0039
   decision 5 measured the two images side by side and kept `-P`.
3. **The keyring** (`pacman-key --init` and `--populate`, end of step 7):
   4 to 10 s, one processor: a new RSA master key (its time varies with
   the prime search) and a local signature on each Arch and Simurvan key.

On the slowest class the installer's own count (83, 84 s, which includes
the E2E's screenshots after the end) sits right under 90 s, and older runs
of the same code reached 89 s: no margin for a cap at 90.

## Decision

1. **The keyring is made beside the next steps.** Right after the image is
   unpacked, the live system's `pacman-key` (the same snapshot's) makes the
   new system's keyring in the background: `--gpgdir` in the new system,
   `--populate-from` its own `/usr/share/pacman/keyrings`, then gpg's agents
   of that directory are stopped and its exit code written to the
   installer's scratch space. No `arch-chroot` runs in the background: the
   steps' own `arch-chroot`s mount `/proc`, `/sys` and `/dev` in the new
   system one at a time, as before. Every pacman transaction in the new
   system waits for the keyring first (the driver cache's in step 7, the
   packages the image lacks in step 10), and step 10 waits for it after
   the boot images at the latest, so the boot loader, the checks and the
   snapshot "as installed" see the whole keyring. A failing `pacman-key`
   fails the install with its output, as before; a job that has not ended
   after ten minutes does too. An install that stops, and every new run of
   the installer, stops a job still running (by its command line, then its
   `pacman-key`, then gpg of that directory), so the next run can erase the
   disk. pacstrap's path (no image on the medium) is unchanged: `pacstrap
   -K` makes the keyring itself.
2. **The image is written at zstd level 1, the system keeps level 3.** The
   subvolumes are mounted with `compress=zstd:1` while the image is
   unpacked (and the live files copied, and the driver cache installed);
   then `mount -o remount,compress=zstd` puts the whole file system back to
   btrfs's default level before `genfstab`, so fstab, the rest of the
   install and the installed system are as before. In btrfs's 128 KiB
   pieces, level 1 took 0.68 times the processor time of level 3 for 3.7 %
   more space (1115 MiB of `/usr`, userspace zstd 1.5, two runs; the
   kernel's zstd is the same algorithm). Every block reads back the same
   whatever its level; files rewritten later get level 3.
3. **The count ends when the disk is let go.** The install job's count
   ("installed through the interface in N s") stopped after the test's own
   `sleep 3` and screenshot that follow the installer's release of the
   disk, about 7 s that were never the install's. It now stops when
   `/run/simurvan/released` appears: from R to the disk let go, which is
   what the person waits for.
4. **A budget per runner CPU class, 90 s at most.** `INSTALL_BUDGET_S` (150
   s since ADR 0037's amendment of 2026-12-04) becomes the target, 90 s,
   for a class with no budget of its own or a run with no CPU row, and
   `INSTALL_BUDGETS_S` holds each class seen so far, set from the runs in
   Measured with room for the runners' spread, none over 90 s. The speed
   summary holds the count to the budget of the class it ran on (the
   `cpu` row of `timings.tsv`), says which in the table, and a run over it
   fails the Speed summary job with a line that names the measure, the
   class and the slowest step of the install (`install-steps.tsv`).
   Each class's first budget is its slowest count in the table above
   (which still held the test's own 7 s, decision 3) plus 6 to 7 s,
   rounded up to 5 s: 90, 80, 75, 75, 70 and 70 s. Every count loses at
   least those 7 s with this change, so each class has at least 13 s of
   room over the slowest run it has had. Lowering a class's budget needs
   three runs of that class under it; raising one needs the run that made
   it necessary, written here.
5. **Not done.** The two boot images side by side (ADR 0039 decision 5
   stands); dropping the fallback image or building it at first boot (ADR
   0035: it is there for the boot the default image fails); a keyring
   shipped in the image (every machine needs its own master key); fewer
   checks of the live files or of the medium (ADR 0025, 0039).

## Measured

ISO E2E runs of this change before its pull request (Saman, 2026-12-06:
proven on a probe branch first): run 47573806403 (decisions 1 and 2 only,
pull request #137, fast ISO, count still with the test's 7 s), runs
47574872782 and 47578370647 (the whole change, branch `probe/r3`,
release ISO; the second reused the first's ISO). Install job, 2 vCPUs,
4 GiB, unencrypted; before = the table above.

| CPU class | run | steps, s (before) | step 7 (before) | archive into btrfs (before) | keyring wait (`pacman-key` before) | step 10 (before) | count, s (before) | budget, s |
|---|---|---|---|---|---|---|---|---|
| Intel Xeon 6975P-C | 47574872782 | 46.8 (46.5 to 52.9) | 26.1 (25.9 to 32.1) | 19 (22 to 25) | 0 (4 to 8) | 14.6 (14.6 to 14.8) | 48 (57 to 63) | 70 |
| AMD EPYC 9V45 | 47578370647 | 51.6 (56.6 to 58.8) | 27.6 (31.1 to 33.5) | 27 (24 to 26) | 0 (7) | 16.3 (17.2 to 17.6) | 54 (66 to 68) | 75 |
| Intel Xeon Platinum 8573C | 47573806403 | 52.2 (59.2) | 26.6 (34.6) | 21 (28) | 0 (6) | 16.2 (16.1) | 61 with the test's 7 s (68) | 75 |

- The keyring was made in full beside the boot images on every run: the
  wait after `mkinitcpio -P` took 0 s (it ended before). The remount back
  to level 3 took 0 to 1 s; on run 47573806403 its write-back (btrfs
  syncs the file system on a remount) showed as 5 s on the next command.
- The Speed summary held each run to its class's budget: 48 s of 70 s,
  54 s of 75 s.
- Not measured after this change: AMD EPYC 7763 (the slowest class,
  83 to 84 s before), AMD EPYC 9V74 and Intel Xeon Platinum 8370C; no
  run of the probe landed on them. The classes measured lost 9 to 15 s of
  count each, so 7763 is expected near 70 s of its 90; its first run is
  written here.
- The encrypted dual-boot job (2 GiB, the medium on emulated USB 2, its
  runner's CPU not logged) is not held to a budget: its steps took 94.1,
  107.6 and 97.8 s (runs 47573806403, 47574872782, 47578370647; 125.9 s
  on run 47541215418 before). Its step 7 waits on reading and checking
  the live files over USB 2 (8, 26 and 24 s after the archive, 21 s
  before): the same code, so the medium, not this change; its keyring
  wait was 0 s and its `mkinitcpio -P` 16 s (25 s before).

## Consequences

- The keyring's 4 to 10 s run beside the boot images instead of before
  them; the wait after `mkinitcpio -P` shows in the timeline as the part
  that was not hidden (`simurvan-keyring-wait`).
- The installed system takes a few percent more space for the files the
  install wrote, until they are rewritten.
- The installer's tests hold the order (keyring begun after the unpack,
  waited for before step 10 and before any pacman transaction; level 1
  mounts, the remount before `genfstab`) and run the keyring job itself
  with stand-ins (it ends, it fails with its output, it never ends and
  is found to stop); `tests/speed_summary_test.sh` holds each class's
  budget at 90 s or less and the line a run over it fails with.
- A new runner CPU class is held to 90 s until three of its runs give it a
  budget of its own.

## Amendment of 2026-12-18: Intel Xeon Platinum 8573C to 85 s; the summary's reason shown

The Speed summary on main failed on run 50346973775 (a24fd56, a release
ISO): 77 s on Intel Xeon Platinum 8573C, over its 75 s. Nothing in the
installer changed; the system it writes did. Since this class's budget was
set, the medium carries the essential apps (ADR 0233), Neovim's packages
(ADR 0235) and the Yaru icons (ADR 0236). Every ISO E2E install on this
class since 2026-12-17 (the installer's count, s; its step 7 and step 10):

| run | commit | ISO | count | step 7 | step 10 |
|---|---|---|---|---|---|
| 50169647493 | f445719 | fast | 51 | 24.4 | 14.2 |
| 50106331563 | b682f2c | fast | 54 | 27.9 | 14.7 |
| 50267275449 | 3ff179b (main) | release | 60 | 33.9 | 14.3 |
| 50312923842 | 5a56375 (Neovim) | fast | 64 | 36.0 | 14.6 |
| 50275117630 | 3474343 (main) | release | 67 | 41.3 | 14.6 |
| 50346380337 | 98740ea (Yaru) | fast | 58 | 31.4 | 15.2 |
| 50346973775 | a24fd56 (main) | release | 77 | 49.2 | 16.3 |

Step 7 (the archive into btrfs) is where the time went: 24 to 28 s before,
31 to 49 s now; its archive part alone took 39 s on run 50346973775 and
26 s on run 50346380337 (the same tree, fast ISO). The other classes ran
within their budgets in the same days (AMD EPYC 7763 up to 83 s of 90,
on run 50331894446; AMD EPYC 9V45 up to 58 of 75; AMD EPYC 9V74 up to 67 of
80; Intel Xeon 6975P-C up to 51 of 70; no run on 8370C).

1. **The 8573C's budget is 85 s.** Its slowest run (77 s) plus the 6 to 7 s
   of decision 4, rounded up to 5 s; still under the 90 s target, which
   stays. No package is taken off the medium to pass it (Saman's standing
   decision). The other classes keep theirs: none has a run over it, and
   a budget is raised only with the run that made it necessary.
2. **An install over its budget says why.** GitHub runs the step with
   `bash -e`, so the script's exit 3 ended the step at once: no summary
   in the job and no `::error::` line naming the measure, the class and
   the slowest step, only "exit code 3". The exit is now taken in an `if`;
   the step writes the summary and its reasons, then fails with exit 1,
   as decision 4 says. `tests/speed_summary_test.sh` runs the workflow's
   own step under `bash -e -o pipefail` (over budget and within it).

Not done here: making the archive part faster. The release ISO's step 7
was slower than the fast ISO's for the same tree on this class (49.2 s
against 31.4 s), but on AMD EPYC 7763 a release and a fast install took
the same time (83 and 82 s; 69 and 68 s), so one run per kind does not
show a cause; it is written here for the next measurement.
