# 0102. Only the kernel's own problems fail its trial

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix SY-20 (low); decision approved by Saman on 2026-12-12 ("only modules/boot/entry/kernel/dkms problems fail a trial"). Amends [0021](0021-limine-bootloader.md) decision 6 (a trial is blessed only when it passes the health check) and [0057](0057-a-failed-kernel-is-never-tried-twice.md) (what is recorded as a failed kernel).
- Does not edit 0021 or 0057 in place.

## Context

A new kernel's first boot is a trial (0021 decision 6): the boot check
blesses it only when the system it started passes the update's health
check with no problem the update did not already have. Any new problem
counted, including ones that have nothing to do with the kernel:
`pacman -Dk`, a program that no longer starts, `/etc/fstab`. The kernel
was then recorded as failed with its fingerprint (0057), so it was never
tried again, while the userspace problem stayed: the previous kernel
runs the same packages. The machine stayed on the old kernel until a
different one arrived, and restarting fixed nothing.

## Decision

1. A health problem fails a trial only when it can be the booted
   kernel's doing, by its key: `modules:` (its modules index), `boot:`
   and `kernel:` (its files in `/boot`, its image), `kernel` (no kernel
   installed), `entry:` (a file a boot entry needs), `dkms:` (a DKMS
   module missing for it). `update::blames_the_kernel` is the one place
   that says so.
2. A trial whose new problems are all of the other kind is blessed as
   before, and the boot check says them (`Check::BlessedWithProblems`),
   pointing to `simurvan doctor` and `sudo simurvan rollback`.
3. A trial with at least one kernel problem fails as before; only the
   kernel problems are its reason and go on record.
4. The update's own health check (before the reboot, which decides the
   undo) is unchanged: every problem still undoes an update.

## Consequences

- A userspace problem after an update no longer keeps a good kernel out
  for good; it is still reported at every boot check until fixed.
- `update::tests::a_trial_whose_userspace_fails_the_health_check_keeps_its_kernel`
  proves the split. The unit test of a failed trial's record now uses a
  modules problem (a `pacman -Dk` failure is no longer a kernel's).
