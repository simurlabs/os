# 0051. The install under 90 s: the keyring beside the boot images, the image written at zstd level 1, a budget per runner CPU class

- Status: proposed (2026-12-06); release step R3 "install under 90 s" (measure, speed, cap)
- Date: 2026-12-06
- Builds on: [0039](0039-faster-install-measured-per-step.md) (every step and command timed; the floor of the design), [0037](0037-fast-pull-request-builds-release-compression.md) and its amendment of 2026-12-05 (the runner's CPU in `timings.tsv`), [0027](0027-image-install-rescue-and-verified-boot.md) (the image on the medium)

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
   Lowering a class's budget needs three runs of that class under it;
   raising one needs the run that made it necessary, written here.
5. **Not done.** The two boot images side by side (ADR 0039 decision 5
   stands); dropping the fallback image or building it at first boot (ADR
   0035: it is there for the boot the default image fails); a keyring
   shipped in the image (every machine needs its own master key); fewer
   checks of the live files or of the medium (ADR 0025, 0039).

## Measured

To be filled from the ISO E2E install job of this change, per CPU class,
against the table above.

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
