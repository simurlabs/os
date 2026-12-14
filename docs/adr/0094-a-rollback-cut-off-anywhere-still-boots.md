# 0094. A rollback cut off anywhere still boots, and the next boot finishes it or takes it back

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-11
- Audit fix SY-1 (high). Builds on [0008](0008-rollback-by-subvolume-swap.md) (rollback by swapping `@`), [0009](0009-update-journal.md) (a journal, recovered at boot), [0010](0010-fallback-boot-entry.md) (the fallback entry, nothing renamed over on FAT), [0021](0021-limine-bootloader.md) (Limine's slots and the kept modules of its amendment of 2026-11-30), [0059](0059-the-removable-path-keeps-a-known-good-config.md).
- Does not edit 0008, 0009 or 0010 in place. Where it differs from them (0008's "every step that fails is undone", which held only for errors returned in the process), this ADR decides.

## Context

`simurvan rollback N` (ADR 0008) renamed `@` to `@.broken-<time>`,
snapshotted N to `@`, copied N's kernel files over the ones in `/boot`,
took any update fallback off and rewrote the Limine entries' command
lines. Nothing on disk said how far it got, nothing armed a fallback
while `/boot` was rewritten, and no boot service looked for a rollback
left half done. Audit SY-1 named what a power cut or `kill -9` left:

- between the rename and the snapshot: no `@` at all, nothing boots;
- after the snapshot, before or during the copy into `/boot`: the new
  `@` (N) booted with the old kernel, whose modules N does not have. The
  EFI partition is `vfat`, a module: `/boot` does not mount, the boot
  stops at `local-fs.target`, and no service runs to notice;
- during the renames into `/boot`: the normal entry's kernel or
  initramfs renamed over on FAT, the pattern ADR 0010 measured as
  "Volume corrupt" and 0-byte files, while the normal entry was the
  default (the rollback even took an update's fallback off first).

## Decision

1. **A rollback journal that the swap leaves in place.** Before anything
   changes, `simurvan rollback` writes `/.snapshots/.simurvan-rollback`
   (`version`, `id` = the UTC time it started, `number`). It lives in
   `@snapshots`, which every root mounts at `/.snapshots` and no rollback
   replaces, on btrfs, so the atomic write (temp file, fsync, rename,
   fsync the directory) is atomic there. snapper reads only numbered
   entries of that directory (`Snapshots::read` and `nextNumber`, with
   `SDir::number_entries`, snapper/Snapshot.cc), so it never sees the
   file. Not the EFI partition: it is FAT, the place ADR 0010 found
   renames unsafe.

2. **The order.** Each step either cannot change what boots, or changes
   it in one atomic step to a consistent kernel and root:

   1. journal;
   2. arm the existing update fallback (`fallback::arm`: on Limine a slot
      with the running kernel, or the slot already the default after a
      failed trial; on systemd-boot the copy under content-hashed names
      and its entry, ADR 0010) and make it the default. From here until
      step 7 the machine starts that kernel, never the files being
      replaced in `/boot`;
   3. `btrfs subvolume snapshot` N to `@.rollback-<id>`, and prepare the
      copy: no `subvolid=` in its fstab, no update journal the snapshot
      carried, a kept copy of the fallback kernel's modules when the
      copy has none (decision 3), and the mark
      `/var/lib/simurvan/rollback-of` holding the id;
   4. `sync`, then swap `@` and the copy in one step,
      `mv --exchange --no-target-directory` (coreutils 9.5 and later),
      which is `renameat2(RENAME_EXCHANGE)`; btrfs allows it for two
      subvolumes ("Two subvolumes (represented as directory) can be
      exchanged as they're a logical link and have a fixed inode
      number", `btrfs_rename_exchange`, fs/btrfs/inode.c). There is
      never a moment without `@`. Then `sync` again, so the swap is on
      disk before `/boot` follows it. **This is the commit point;**
   5. the old root, now `@.rollback-<id>`, is named `@.broken-<id>`;
   6. N's kernel files go into `/boot` (`boot::restore_from`, every file
      staged, synced and checked first, then renamed in and settled).
      The fallback is still the default, so a cut during the renames
      boots the fallback;
   7. the fallback is taken off (`fallback::after_rollback`: on Limine
      `LoaderEntryDefault` removed, on systemd-boot `bootctl
      set-default` back to the admin's choice). One EFI variable write
      switches the machine from the fallback kernel to N's own, whose
      files are settled on disk by then;
   8. the Limine entries' command lines follow N's records (as before,
      audit SYS-04), the mark goes, then the journal.

   The audit suggested also writing N's kernel under new content-hashed
   names and switching the entry to them. With the fallback armed from
   step 2 to step 7 that adds nothing: the files in `/boot` are not
   started while they are renamed, and they are settled before the one
   write that makes them the default. It would cost a third kernel and
   initramfs on the EFI partition.

3. **The fallback kernel finds its modules on either root.** Between
   steps 4 and 7 the fallback kernel starts N. When N has no modules of
   that kernel's release (from the image's header, `modules::
   kernel_version`; else the running kernel's), the old root's directory
   is copied into the copy before the swap (`cp -a --reflink=auto`, so
   it costs no space while the extents are shared) and marked as kept,
   exactly as ADR 0021's amendment keeps a removed kernel's modules
   (`.simurvan-kept`, `.simurvan-pkgbase`, no `pkgbase`). On Limine
   `modules::prune` removes it once no entry starts that kernel, and
   `simurvan update` moves it out of pacman's way when that release is
   installed again (`stash_for`). Without it, a cut there booted a kernel
   with no `vfat` module, so `/boot` never mounted and recovery never
   ran.

4. **The next boot finishes it or takes it back.** `simurvan update
   --recover` (the boot service, `simurvan-update-recover.service`, now
   started when either journal exists: `ConditionPathExists=|…` for each,
   systemd.unit(5)) first looks at the rollback journal, with the btrfs
   top level mounted:
   - past the commit point (`@` carries the mark with this id, or the
     old root already has its `@.broken-<id>` name without it): finish,
     steps 5 to 8, each finding its own work done when it ran before;
   - before it: delete the copy (under `@.rollback-<id>`, or under
     `@.broken-<id>` when it carries the mark, see decision 5), put the
     root's own kernel files into `/boot` (only the files that differ,
     decision 6), take the fallback off (`fallback::disarm`, which on
     Limine keeps a failed trial's slot the default, ADR 0057), close
     the journal.
   Then the update journal is recovered as before. A recovery cut off is
   finished by the next. While the journal exists, `simurvan rollback`
   and `simurvan update` refuse and say to run `simurvan update
   --recover`.

5. **A failure in the process is still put back** (ADR 0008, audit
   SYS-08), in an order that a cut keeps bootable. Before the commit
   point: the copy is deleted, the boot state from before is put back
   (variables, markers, the Limine config), the journal closed. After
   it: the boot state right after arming is put back first (the
   fallback the default again), then `@` and the old root are swapped
   back with the same atomic exchange, then the old root's kernel goes
   into `/boot`, then the boot state from before, then the copy (now
   under the other name, marked) is deleted; the journal goes only when
   all of it worked, so a cut during the way back is taken back at the
   next boot. When a step of the way back fails, the error says where the
   roots are and the hand steps for that state, as before.

6. **`boot::restore_from` writes only the files that differ.** A file
   already identical is not staged or renamed again, so a recovery that
   runs it a second time, or a take-back where `/boot` was never
   touched, renames nothing over anything on FAT.

## Consequences

- A rollback cut off anywhere boots a kernel with its own initramfs on a
  root that has its modules, and the next boot (or `simurvan update
  --recover`) ends it in one of two states: the rollback whole (N is `@`
  and boots its own kernel through the normal entry, the old root is
  `@.broken-<id>`) or none of it (`@` and the boot as before). Proven by
  `rollback::tests::cut`: a simulated machine (subvolumes, the top level,
  the EFI partition and its variables), killed at every step boundary of
  the rollback (every program it runs, before and after, and every fail
  point), booted as the disk was left, checked, recovered, checked; and
  for each of those, the recovery killed at every one of its own
  boundaries, booted and recovered again. On systemd-boot, on Limine, and
  on Limine after a failed trial.
- Not proven: FAT's own behaviour under a cut (the simulated EFI
  partition is a directory; ADR 0010's power-cut tests on the x86_64 ISO
  cover the fallback); `mv --exchange` on real btrfs is exercised by the
  end-to-end rollbacks (tests/e2e), not by a power cut. No real hardware.
- A rollback now needs what an update needs to arm the fallback: room on
  the EFI partition for one copy of the kernel on systemd-boot, a whole
  default slot on Limine. When the fallback cannot be set up, the
  rollback changes nothing and says why (before, it went ahead
  unprotected).
- A machine with no boot entries to arm (a VM started with `-kernel`) has
  no fallback; its rollback is as safe as its loader.
- On systemd-boot the kept module copy stays in the restored root (the
  fallback entry, still in the menu, starts that kernel); nothing prunes
  it there. It is a reflinked copy while the old root exists.
- A rollback cut off before its commit point is taken back, not finished:
  the user runs it again (the recovery says so).
- Compared with the third-party distro (its boot documentation, "Restore", read
  2026-12-11): its systemd-boot restore stages a journal and a writable
  copy, records both roots by subvolume UUID and does the renames in an
  initramfs hook of a maintenance boot, with nothing running, each step
  checking what is done; its Limine machines restore through
  `limine-snapper-restore`. Simurvan keeps the rollback from the running
  system, effective at the next boot, and gets the same "resume or roll
  back" from one atomic exchange and a mark inside the copy. No code or
  text was taken from it.
