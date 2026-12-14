# 0155. An undo restores the kernel in place while the fallback boots

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Audit fix RX-SY-5 (medium).
- Changes the contract of `boot::restore_from` that
  [0010](0010-fallback-boot-entry.md) and
  [0021](0021-limine-bootloader.md) build on, for the time the update
  fallback is armed; neither body is edited.

## Context

`boot::restore_from` puts a kernel set from a copy (a snapshot's, the
restored root's, the running root's) back into `/boot`. It staged every
file that differs (copied beside, synced, checked) before renaming any,
so a failure while staging left `/boot` untouched. That needs free room
on the EFI partition for both kernel sets at once: the changed kernel
images, initramfs images and fallback initramfs images, often 100 to
300 MB, more with a second kernel or the NVIDIA modules in the
initramfs.

The update's pre-flight (`check_boot`, `limine::arm`) reserves room only
for the slot copy and 16 MiB (`ARM_HEADROOM`). After a kernel update the
partition holds the new set and the slots. An undo, in the run or at the
next boot, then failed with ENOSPC while staging; the journal stayed at
`undoing`, every boot tried again and failed, and every later
`simurvan update` refused ("an earlier update did not finish"), security
updates included. The suggested `simurvan rollback <pre>` runs the same
routine and failed the same way.

Every caller in an update or a rollback runs it with the update fallback
armed: the default entry boots the fallback's own copy of the kernel (a
Limine slot, or the systemd-boot fallback entry's files under
`/boot/simurvan-fallback`), never `/boot`'s set. Keeping `/boot`'s set
whole at every moment buys nothing then; a power cut halfway through the
renames already left it mixed.

## Decision

1. **With the fallback armed** (`fallback::is_armed`), `restore_from`
   restores in place: first the kernel files the copy does not have go
   (except ones a boot entry names, as before), then each changed file is
   removed and its copy staged and renamed in its place (stage, rename,
   `settle_rename`), the file that frees the most room first (copy's size
   minus `/boot`'s, smallest first). Usage on the partition then falls
   while files shrink and rises while they grow, so it never exceeds the
   larger of the set before and the set after; the copy being written is
   the only copy of that file on the partition.
2. **Without the fallback armed**, `/boot`'s set is what boots, and the
   old contract stays: every differing file is staged before any is
   replaced, and a failure while staging leaves `/boot` untouched.
3. **No extra pre-flight reservation.** An undo ends with the set from
   before the update plus the slot copy, which `check_boot` already
   reserved with its headroom, and by (1) it needs no more than the
   larger of that and the set it replaces, which was on the partition.
   Reserving a whole kernel set more would refuse updates on machines
   that update today.
4. A run stopped anywhere (a copy that fails, a cut) is finished by the
   next run: a missing or wrong file is copied again, a temp file is
   replaced or swept (audit SY-15). The fallback stays the default until
   the undo or rollback has finished.

## Consequences

- An undo on an EFI partition that holds one kernel set and the slots
  finishes, instead of leaving the journal at `undoing` and every update
  refused.
- While the fallback is armed, a failed restore can leave `/boot`'s main
  pair half restored or a file missing. Nothing boots it before the
  restore is finished: the default is the fallback, and the menu's
  normal entry is a manual choice.
- A rollback to a snapshot whose kernel set is larger than the free room
  plus the set it replaces still fails (the set after does not fit); it
  is then taken back as before (ADR 0094).
- Tests: `boot::tests::an_undo_with_the_fallback_armed_never_needs_room_for_two_kernel_sets`
  (before: the first staged file already needed both sets' room),
  `an_undo_with_the_fallback_armed_stopped_anywhere_finishes_when_run_again`,
  `without_the_fallback_armed_a_failed_restore_still_leaves_boot_untouched`;
  the rollback cut tests (`rollback::tests::cut`) boot at every step with
  the in-place restore.
