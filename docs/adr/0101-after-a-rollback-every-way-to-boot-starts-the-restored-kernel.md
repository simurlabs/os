# 0101. After a rollback, every way to boot starts the restored root's kernel

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix SY-10 (medium). Amends [0059](0059-the-removable-path-keeps-a-known-good-config.md) (when the known-good config is written) and [0094](0094-a-rollback-cut-off-anywhere-still-boots.md) (what a rollback's boot steps do on Limine). Builds on [0021](0021-limine-bootloader.md) (the slots).
- Does not edit 0059 in place.

## Context

On Limine a rollback puts snapshot N's kernel files in `/boot` and takes
the slot default, trials and the armed marker off (0094). It left the two
slots (`simurvan/slot-a`, `simurvan/slot-b`, the "previous" entries) and
the removable path's `EFI/BOOT/limine.conf` (0059) as they were. Those
slots hold kernels of the root the rollback replaced; the module trees
kept for them live in that root's `/usr/lib/modules`, not in N's. So
"previous" in the menu, and a firmware that falls back to `/EFI/BOOT`
(the case 0059 exists for), started a kernel N cannot load a module for.
The next update refilled only the spare slot, so the known-good one
stayed stale until a trial was blessed.

0059 writes the known-good config only after a blessed trial: it should
name only a kernel that booted. After a rollback the slot it names holds
a kernel that no longer has modules on the root at `@`, which is worse
than a kernel not yet seen booting with this root.

## Decision

1. A rollback's last Limine step (`limine::after_rollback`, run by the
   rollback and by its recovery) fills both slots from the current
   entry's files, which are N's own kernel after the rollback.
2. The slot the known-good config names is filled last. The other slot
   is filled and checked first, the known-good config is then written to
   name it, and only then is the named one refilled, so the removable
   path names a whole slot at every moment, as 0059 requires.
3. When there was a known-good config, `simurvan/known-good-pending` is
   written for the slot it now names, so the boot check writes the
   config again once N's kernel has booted, from the entries as the
   rollback leaves them (their command lines follow N's records). Until
   that boot the config names N's kernel, which booted while N ran but
   not yet since the rollback: that is the amendment to 0059.
4. A slot that already holds these files is not written again, so a
   recovery that runs the step again finishes it; a failure fails the
   rollback's boot steps as any other (0094 puts the old root back).

## Consequences

- "Previous" in the menu and the removable path start a kernel the
  restored root has modules for, from the rollback on.
- A rollback on Limine writes up to two kernels and initramfs images to
  the EFI partition: one more slot than before.
- `rollback::tests::cut` checks after every cut that each whole slot,
  and the slot the known-good config names, start a kernel `@` has
  modules for; `rollback::tests::after_a_rollback_on_limine_every_entry_and_the_removable_path_boot_the_restored_kernel`
  checks the slots and the config directly.
