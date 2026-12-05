# 0051. The install in 90 seconds, measured by the installer and held in CI

- Status: proposed
- Date: 2026-12-05

## Context

Release step R3 asks for an offline install from the ISO that is done in
90 s or less on a typical modern machine (an SSD or NVMe disk, four or
more processors), with the time measured and held in CI, so that it stays
that way for a system meant for everyone, on old and new hardware.

What was there (ADR 0037, 0039): every install's steps came out over
virtio-serial as events with a millisecond clock (`install-events.jsonl`),
the E2E turned them into `install-steps.tsv` and a per-command timeline,
and the speed summary held "the installer's own count" to 150 s. That count
was not the installer's: it was the guest script's `date +%s` around the
install through the interface, about 10 s more than the steps in every
run, most of it the test's own waits for its last screenshot (3 s and
4 s) and its one-second polling. The guided installer's log carried no step
seconds, letting go of the disk after the last step (the last `sync`, the
unmount) was timed nowhere, and no check failed the install job on its
time.

What the install costs, read from the last ten complete ISO E2E install
jobs (runs 47516132462 to 47538180832, `e2e/iso-*` branches:
`install-steps.tsv`, `install-timeline.tsv`), 2 vCPUs under KVM on GitHub's
4-core runners, fast ISO (ADR 0037):

| | range | share |
|---|---|---|
| all twelve steps | 46.5 to 73.8 s | |
| step 7, of which the archive (the live system's files copied beside it) | 22 to 35 s | about 45 % |
| step 7, of which `pacman-key --init` and `--populate` in the new system | 4 to 10 s | about 12 % |
| step 10, of which `mkinitcpio -P` (the two boot images, one after the other) | 14 to 24 s | about 28 % |
| the other nine steps and the rest of 7 and 10 | about 8 s | about 13 % |

The thirty runs before them (their `e2e/iso-*` branches, 2026-12-03 to
12-05, runs 47296427013 to 47468584531) took 44.5 to 78.1 s. By CPU class the
spread is the runner's: Intel Xeon 6975P-C 46.5 to 52.9 s, AMD EPYC 7763
73.8 s, the rest between. The encrypted install of the dual-boot job
(2 vCPUs, 2 GiB, the ISO on a USB 2 stick read at 30 MB/s, beside Windows)
took 94.5 to 117.6 s over its last ten runs.

So the target is already met on CI's 2-vCPU VM, by every one of those
forty runs; what was missing is the measure itself and the guard. Three
costs are large enough to matter and could be cut without dropping a
check: the keyring, made after the archive although nothing in the archive
is needed to make it; the two boot images, built one after the other; and
the install VM itself, which has half the processors of the target
machine.

## Decision

1. **The installer measures what the person waits.** A monotonic clock in
   the installer (`simurvan-install-core::timing`) times each step, the
   install (from the confirmed plan to the installed mark) and letting go
   of the disk, and writes them with the machine's processor count to
   `/run/simurvan/install-times.tsv` (format 1: `cpus`, `step`, `total`,
   `release`, `waited`), on the guided install and the unattended one
   alike. **`waited` = `total` + `release`** is the measure: what the
   person waits after confirming until the installer says Done. The
   guided installer's log ends each run with every step's seconds and the
   wait; the unattended one prints them on its ok lines. Tenths are never
   rounded down, so a budget is never met by rounding.
2. **The budget is checked where the install ran, and fails the job.**
   The live system prints the file as `E2E-TIMES` lines; the host reads
   the last run's (`tests/ci/install_budget.py check`), checks `total`
   against the installed event over virtio-serial (two channels of one
   clock, within 2 s) and fails the job when `waited` is over its budget,
   after the boots, so a slow install still has them tested. A missing,
   malformed or unfinished file fails it too. A run without KVM is
   measured, never judged.

   | Job | Configuration | Budget |
   |---|---|---|
   | `install` | ISO E2E install job: KVM, 4 vCPUs on a 4-core runner (2 on a smaller one), 4 GiB, the ISO as a SATA DVD read from the runner's disk, a virtio disk, unencrypted | **90 s** |
   | `dualboot` | the encrypted install beside Windows: KVM, 2 vCPUs, 2 GiB, the ISO on a USB 2 stick read at 30 MB/s | **150 s** |

   The speed summary shows the same `install` budget, read from
   `install_budget.py`, against the same measure (`--installed-seconds` is
   now `waited`, rounded up), instead of 150 s against the guest's
   `date +%s`.
3. **The CI budget is the target, on a machine no faster than the
   target's.** No install on real hardware has been measured, so no
   CI-to-hardware ratio is claimed from a measure. What is stated instead
   is a bound: the install job's VM has, for each thing the install waits
   on, at most what the target machine has (four processors, KVM's
   overhead on top; a disk that is a file on a shared runner's disk; 4 GiB),
   so its time is taken as an upper bound of the target's, a ratio
   CI : hardware of at least 1. With that ratio the target's 90 s is the
   job's budget as it is, with no allowance. Its margin against the
   measure: the slowest of the forty 2-vCPU runs, 78.1 s, is 13 % under
   it; the newest ten (46.5 to 73.8 s) 18 % and more. The one resource
   CI has more of is the medium: CI reads the ISO from the runner's disk
   cache, a person from a USB stick. The target holds for a stick that
   reads at USB 3 speed; the slow end, a USB 2 stick at 30 MB/s on two
   processors with 2 GiB and encryption, has its own measured budget
   (150 s, 1.28 times the slowest of its ten runs) instead of the
   target's.
4. **The install VM has the target's processors.** The ISO E2E install VM
   gets 4 vCPUs when the runner has four or more processors (GitHub's do),
   2 otherwise (`ISO_E2E_INSTALL_CPUS` sets it); nothing else runs while
   it does. Every boot after it, and the dual-boot job, keep 2: the slow
   end stays measured.
5. **The keyring is made beside the archive.** The new system's pacman
   keyring is made while the root archive unpacks, by the live system's
   `pacman-key --gpgdir /mnt/etc/pacman.d/gnupg` (`--init`, then
   `--populate`), the way `pacstrap -K` makes it, in a directory the
   archive never holds (`iso/image-lib.sh` prunes it); its agent is
   stopped when it ends. It is kept only when it is the keyring the new
   system's own `pacman-key` would have made, checked after the archive
   and the live files are in: it finished without an error, the live
   system's `/usr/share/pacman/keyrings` (what `--populate` read) and the
   new system's are the same files byte for byte, and both systems have
   the same `pacman` and `gnupg` (the programs that wrote it). Otherwise
   it is removed and made in the new system, as before; the install's log
   says which and why. The archive's command fails on the archive alone,
   and waits for the keyring before it returns. A run cut off before then
   is let go of as before, its `pacman-key` and `gpg` first.
6. **The two boot images are built side by side where that is a gain.**
   On a machine with four processors or more online and 2 GiB or more
   available, step 10 builds the preset's default and fallback images in
   two `mkinitcpio` processes at once, with exactly the preset's options
   (`DEFAULT_BUILD`, `FALLBACK_BUILD`, held to the preset by a test,
   which also holds that the preset sets nothing else `-P` would apply);
   both must succeed. On fewer processors it stays `mkinitcpio -P`: ADR
   0039 measured side by side on 2 vCPUs as no gain, and that stands. The
   install's log says which it was, on how many processors and how much
   memory.

## What was not done, and why

- **Decompression is not the cost to cut.** zstd decompresses on one
  thread whatever `-T` says; the archive is about 290 MiB packed (ADR
  0027's measure of the release image) and decompresses in a few seconds
  of the 22 to 35 s. The rest is writing about 1 GiB of the archive and
  1.4 GiB of the live system's files (10,197, each checked against its
  SHA-256) into btrfs with zstd compression on the guest's processors.
  Lowering btrfs's compression level during the install would trade disk
  space for time on every machine; not decided here.
- **No duplicate initramfs build was found in the image path.** The
  driver cache's packages today (thermald, VA-API and Vulkan drivers,
  bolt, libcamera, asusctl, framework-system, libsmbios) touch none of the
  paths that start mkinitcpio's or Simurvan's boot-backup hook; the
  microcode packages, which do, are in the image. Should the cache come
  to carry firmware or modules, its `pacman -U` in step 7 would build the
  images once before step 10 builds them again: a test-backed deferral of
  those two hooks is the fix then.
- **The fallback image is not left for the first boot.** It would save
  most of a build, but the first boot would have no fallback (ADR 0035).
- **Fonts, ldconfig and GTK caches** are already the image's own (ADR
  0039: `fc-cache` updates only what is out of date); the timeline shows
  no command of them over a second.

## Measured

Before (2 vCPUs, the ten runs above): steps 46.5 to 73.8 s; keyring 4 to
10 s after the archive; boot images 14 to 24 s one after the other.

After: to be filled from the first runs of this change (the install job's
`install-times.tsv` and its timeline). Expected, an estimate and not a
measure: the keyring's 4 to 10 s mostly off the critical path on four
processors (it uses one beside the archive's), the boot images taking
about the longer of the two instead of both, and the archive somewhat
faster on twice the processors; together roughly 30 to 50 s on the install
job. On the dual-boot job (two processors) only the keyring can gain, by
how much its processor is free beside the archive's.

## Consequences

- A run whose install is slower than its budget is red, in the job that
  installed, with the steps and the slowest three in the log; the speed
  summary shows the same number against the same budget.
- The budgets are lowered only when three runs hold the lower number, and
  raised only with the measure that made it necessary, in a new ADR or a
  dated amendment of this one.
- The install job's VM has four vCPUs: its seconds are not comparable with
  runs before this change by count alone; `install-times.tsv` names the
  processors of each run.
- The keyring may now be made by the live system's programs; when they
  are not the new system's own, the install says so and makes it in the
  new system, so a later ISO that pairs a different live root with the
  image costs time, never a keyring the new system did not make itself.
- Real hardware is still unmeasured. The first installs on real machines
  should send their `/run/simurvan/install-times.tsv` (it names the
  processors and every step) so the ratio in decision 3 can be measured
  instead of bounded (release step R5, honest hardware reports).
