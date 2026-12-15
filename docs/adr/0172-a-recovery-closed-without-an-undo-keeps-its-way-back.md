# 0172. A recovery closed without an undo keeps its way back, and trusts pacman's log only in the boot that wrote it

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Audit fix RV-SYS-1 (high) with RV-SYS-2 (medium).
- Amends [0154](0154-a-hangup-during-an-update-is-held.md) decision 3
  (recovery closes, without an undo, an update whose pacman began no
  transaction) and replaces its consequence on `PreTransaction` hooks
  (decision 5 here). Its body is not edited.

## Context

ADR 0154 decision 3 closes a journal left at `pacman` without an undo
when `/var/log/pacman.log` has a `[PACMAN] Running` line since the
update started and no `[ALPM] transaction started` line, and deletes the
update's pre snapshot.

A journal is left at `pacman` in practice after a power cut or a crash:
within one boot an orphaned pacman runs on, and recovery refuses while it
does. libalpm writes its log with `vfprintf` and `fflush` and no `fsync`
(`lib/libalpm/log.c`). btrfs without `flushoncommit` (Simurvan sets none)
can commit the metadata pacman changes right after that line (old files
unlinked, new entries under `/var/lib/pacman/local`) while the appended
line is still only in the page cache. After the power cut the log says
"no transaction", `@` holds a half-applied upgrade, and recovery closed
the journal, deleted the only snapshot to go back to, and took the
fallback off. That is the case ADR 0009 exists for, and it ended worse
than before ADR 0154. A power cut was not reproduced for this ADR; the
reasoning is from libalpm's source and btrfs's documented mount options.

## Decision

1. **The pre snapshot is never deleted when recovery closes a journal at
   `pacman`.** If the judgement is wrong, the snapshot is still the way
   back (`simurvan rollback <pre>`, named in the warning recovery
   prints). It is not an update pair, so the prune removes it with the
   older updates (audit RX-SY-8) and it never pushes a real rollback
   point out.
2. **The update records the boot it started in.** The journal gains
   `boot=`, the kernel's `/proc/sys/kernel/random/boot_id` when the
   update began.
3. **pacman's log alone is trusted only in that boot.** Within the boot
   that wrote it, the log is read from the same page cache pacman wrote
   to, whether or not it reached the disk, so ADR 0154's proof stands as
   it is.
4. **In any other boot, or with no boot recorded, the log's proof must
   be confirmed by snapper.** Recovery runs `snapper status <pre>..0` and
   closes the journal only when it lists no change under `/usr` or
   `/var/lib/pacman/local`. For each package, libalpm removes the old
   version's files and then its entry under `/var/lib/pacman/local`, and
   creates the new version's entry there before it extracts the new files
   (`lib/libalpm/add.c`, `commit_single_pkg`; `lib/libalpm/remove.c`,
   `_alpm_remove_single_package`). Nearly every package has files under
   `/usr`, and btrfs commits metadata in the order it was made. So a
   package change that reached the disk shows in these trees, but for the
   narrow cases named under Consequences. A change in either tree, or a
   status that cannot be read, is undone as ADR 0009 says.
5. **A hook or a scriptlet in the log is a change.** libalpm runs the
   `PreTransaction` hooks before it logs `transaction started`
   (`lib/libalpm/trans.c`) and logs each as `[ALPM] running '<hook>'...`
   (`lib/libalpm/hook.c`); what hooks and scriptlets print is logged as
   `[ALPM-SCRIPTLET]`. mkinitcpio's `60-mkinitcpio-remove.hook` deletes
   the kernel and its initramfs images from `/boot` when the kernel's
   version changes, before the transaction. Either line since the update
   started is no proof that nothing changed: the update is undone, `/boot`
   from the pre snapshot's copy with it. This replaces ADR 0154's
   consequence that such a hook's change is not undone.
6. **A closed recovery puts `/boot` back before the fallback goes off.**
   The hook's line can be lost with the rest in a power cut, and
   `snapper status` does not see the EFI partition. `@`'s boot backup
   (`/var/lib/simurvan/boot`) holds the kernel set from before the update:
   the update copies it before its journal's first line, and the
   `PostTransaction` hook that refreshes it never ran. Recovery restores
   `/boot` from it while the fallback is still the default; when that
   fails, the journal stays at `pacman`, the fallback stays, and the next
   recovery tries again.

Rejected: requiring the snapper check in the same boot as well. Within
that boot the log is whole, and the check would undo a person's own
`make install` under `/usr` made since, which ADR 0154 set out to keep.
Rejected: the boot check alone, undoing every later-boot case. A power
cut while pacman was still downloading would again take back everything
changed in `@` since the update started.

## Consequences

- After a power cut that lost `transaction started`, the half-applied
  update is undone at the next boot, as before ADR 0154.
- A closed recovery leaves the update's pre snapshot until the prune;
  `snapper list` shows it as a lone `pre`.
- A journal written before this ADR has no `boot=`: its recovery needs
  the snapper check.
- An update that installs again a kernel release whose modules were kept
  (ADR 0021) moves that kept directory into
  `/usr/lib/modules/.simurvan-stash` after the pre snapshot, before
  pacman starts. For such an update the snapper check always sees a
  change under `/usr`, so in a later boot it is undone, the stash with
  it; the safe direction.
- Changes outside `/usr` and `/var/lib/pacman/local` (in `/etc`, service
  data) never decide the question. A cut in a later boot that lost the
  log line and had changed only such paths (a package's `pre_upgrade`
  scriptlet, the old files of a package with none under `/usr`) is not
  undone; its pre snapshot, kept, is the way back.
- A `/boot` changed by hand after a cut and before the recovery that
  closes it goes back to the kernel set from before the update; any
  pacman transaction since (another line in the log) leads to the undo
  instead.
- Tests: `update::tests::a_log_line_lost_in_a_power_cut_is_no_proof_that_nothing_changed`
  (before: closed without an undo, `snapper delete 60`),
  `a_later_boot_closes_only_when_snapper_sees_no_package_change`,
  `the_journal_names_the_boot_the_update_started_in`,
  `recover_closes_an_update_whose_pacman_began_no_transaction` (now in the
  same boot, and no `snapper delete`), `journal::tests`,
  `snapper::tests::status_lines_are_read_as_their_paths`,
  `a_cut_during_the_pre_transaction_hooks_is_undone_with_boot` (before:
  closed, `/boot/vmlinuz-linux` missing),
  `a_closed_recovery_puts_boot_back_before_the_fallback_goes_off` (before:
  closed with `/boot` empty of its kernel).
