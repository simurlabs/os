# 0086. Install in seconds: the measured baseline and the plan from 69 s to a record

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Builds on: [0039](0039-faster-install-measured-per-step.md) (every step and command timed), [0051](0051-install-under-90-s.md) (budget per runner CPU class)

## Context

Saman, 2026-12-11 03:24 +03:30: only install speed. First a whole install
in 10 to 20 s, then a record of 3 to 5 s, measured and trustworthy; and an
ISO that builds bit for bit the same twice, beyond the third-party distro's 4.6.1. No record
is claimed here: only what CI measured.

## Baseline

ISO E2E run 48676311969 (main 059b5a6, 2026-12-11), install job, a **VM**
(2 vCPUs, unencrypted) on the slowest runner class, AMD EPYC 7763. Not real
hardware. `install-steps.tsv`, seconds:

| step | name | s |
|---|---|---|
| step 1 | Use Simurvan's package snapshot | 0.0 |
| step 2 | Prepare the disk | 1.9 |
| step 3 | Partition | 1.1 |
| step 4 | Make the file systems | 0.1 |
| step 5 | Btrfs subvolumes | 0.1 |
| step 6 | Get the base system | 1.0 |
| step 7 | Install the base system | 38.7 |
| step 8 | Configure the system | 1.6 |
| step 9 | Create the user | 0.2 |
| step 10 | Add Simurvan | 23.8 |
| step 11 | Install Limine | 0.6 |
| step 12 | Check the new system | 1.3 |

Baseline total: 70.4 s

Steps 7 and 10 are 62 s of it: unpacking and re-compressing the root, and
building the boot images with mkinitcpio. Everything else is 8 s.

## Decision

The program, each its own pull request with tests and numbers from CI:

- **S0 measure.** This ADR: the baseline above, one table per runner class.
- **S1 image-based install.** A prebuilt root image on the ISO, written by block copy (systemd-repart CopyBlocks, then grow), no archive extraction on the critical path; zstd on all threads where a stream remains.
- **S2 prebuilt boot.** A unified kernel image and bootloader built with the image, so no mkinitcpio at install; one sync at the end, no per-file fsync.
- **S3 parallel and deferred.** Partition and format while the user answers; hardware packages and non-critical configuration move to the first boot, verified there.
- **S4 reproducible ISO.** SOURCE_DATE_EPOCH fixed, a .buildinfo, two independent CI builds that must be bit-identical (diffoscope on a difference), a signed attestation.
- **S5 tighten the gate.** The E2E budget lowered step by step to the measured number, only after three runs of a class under it (ADR 0051 rule).

## Consequences

Every step reports VM or real hardware beside its number. A record is
written into an ADR only with the CI run id that measured it.
