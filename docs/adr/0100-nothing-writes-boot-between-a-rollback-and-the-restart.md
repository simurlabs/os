# 0100. Nothing writes `/boot` between a rollback and the restart

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix SY-9 (medium). Builds on [0008](0008-rollback-by-subvolume-swap.md) (rollback by subvolume swap) and [0094](0094-a-rollback-cut-off-anywhere-still-boots.md) (a rollback cut off anywhere still boots).

## Context

`simurvan rollback N` swaps snapshot N in as `@` and puts N's kernel files
into `/boot`, but the machine keeps running the old root (now
`@.broken-<time>`) until it restarts. `/boot` is the EFI partition (or a
plain directory on it), outside every snapshot, so it already belongs to
N, while pacman, `mkinitcpio` and DKMS on the old root still write to it.
A `pacman -Syu` in that window puts a kernel and initramfs in `/boot` that
N has no modules for; the next boot then starts N without them.

Nothing said so. `simurvan update` happened to stop, because the layout
check reads `/@.broken-…` in mountinfo, but with a layout error, not with
the reason; a second `simurvan rollback` and plain pacman were not stopped
at all.

## Decision

1. A rollback that finishes writes `/run/simurvan/rollback-pending`,
   naming the snapshot and saying to restart now. `/run` is a tmpfs: the
   restart, and only the restart, removes it. It is written after the
   boot steps and before the rollback journal is removed, so a rollback
   cut off before that point is still finished by its recovery, which
   runs after a restart.
2. A new pacman hook, `00-simurvan-rollback-pending.hook`
   (`PreTransaction`, `AbortOnFail`, every package, install, upgrade and
   remove), refuses every transaction while the marker is there and
   prints its words.
3. `simurvan update` (before anything else it checks) and `simurvan
   rollback` refuse with the same words (`Busy`), instead of
   relying on the layout check.
4. `mkinitcpio` and DKMS run by hand are not guarded: they have no hook
   point. docs/ROLLBACK.md says to restart right after a rollback and to
   leave them until then.

## Consequences

- The window between a rollback and the restart can no longer put a
  kernel into `/boot` through pacman or Simurvan; the user is told why
  and what to do in the same words everywhere.
- A failure to write the marker does not undo a good rollback: it is said
  (restart now, no pacman until then) and the rollback still succeeds.
- `tests/rollback_pending_hook_test.sh` runs the hook's own check against
  a marker; `rollback::tests::after_a_rollback_pacman_and_updates_wait_for_the_reboot`
  and `update::tests::an_update_after_a_rollback_waits_for_the_reboot`
  cover the rest.
