# 0095. An update journal belongs to the root that wrote it

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-11
- Audit fix SY-2 (high). Builds on [0009](0009-update-journal.md) (the update journal, recovered at boot) and [0094](0094-a-rollback-cut-off-anywhere-still-boots.md) (the rollback journal).
- Does not edit 0009 in place. It corrects one sentence of 0009's decision: "a Simurvan snapshot only ever holds the harmless `started` state". That was false; this ADR decides what makes it harmless.

## Context

The update journal lives in `@` (`/var/lib/simurvan/update/journal`), so
every snapshot of `@` holds it as it was when the snapshot was taken.
ADR 0009 counted on Simurvan's own snapshots holding only `started`. They
do not:

- the post snapshot is taken after the journal says `applied pre=N
  code=0` (no `post=` yet): `converge_and_snapshot` writes it first, so a
  cut during the snapshot is still undone;
- the "(interrupted)" snapshot that recovery takes holds `pacman` or
  `undoing`;
- any snapshot taken while an update runs (snapper's timeline, by hand)
  holds whatever phase it was in.

`simurvan rollback` removes the copy a restored root carries. The manual
rollback in docs/ROLLBACK.md did not, and its most natural choice, the
*after* snapshot of the last good update, carries `applied`. The restored
root then booted, `simurvan-update-recover.service` found an unfinished
journal and undid that update too (`snapper undochange pre..post`, every
changed package's files, the kernel files of `pre` over the ones just
copied): one update further back than the user chose. On Limine the hand
steps also left `LoaderEntryDefault` and the `armed`/`trial` markers as
they were, so a slot kernel could boot the restored modules.

Moving the write after the post snapshot does not help: the post
snapshot would then hold `pacman`, which is just as unfinished, and the
interrupted snapshot holds `undoing` whatever the order.

## Decision

1. **Every write records the root.** `journal::write` adds
   `root=<id>`: the btrfs id of the subvolume mounted at `/`, from the
   `subvolid=` btrfs lists among its options in `/proc/self/mountinfo`
   (`btrfs_show_options`, fs/btrfs/super.c). A snapshot is a new
   subvolume, and so is a root made from one (`btrfs subvolume snapshot`),
   whoever makes it: it has a new id.
2. **Recovery leaves another root's journal alone.** When the journal is
   unfinished and its `root` is not the running root's,
   `simurvan update --recover` closes it (`finished`, saying it was left on
   another root, which this root was restored from) and undoes nothing:
   `Recovered::AnotherRoot`. The update it tells of happened, or was being
   undone, on that other root.
3. A journal with no `root=` (written before this) is trusted as before,
   and so is every journal when the running root's id cannot be read.
4. **The hand steps in docs/ROLLBACK.md** remove the restored copy's update
   journal and finish what `simurvan rollback` does on the EFI partition:
   on Limine the boot variables (`LoaderEntryDefault`,
   `LoaderEntryOneShot`) and the `armed`, `trial` and `trial-failed`
   markers; on systemd-boot, when the fallback is armed
   (`/boot/simurvan-fallback/armed`), the default it replaced (its
   `previous=` line, or none, with `bootctl set-default`) and the marker.
   They also say not to restore by hand while a rollback journal
   (`@snapshots/.simurvan-rollback`, ADR 0094) is there.

## Consequences

- A root restored from any snapshot, by `simurvan rollback` or by hand, is
  never moved further back than the snapshot chosen. Proven by
  `update::tests::a_root_restored_by_hand_is_not_undone_further`: the
  after snapshot of an update (journal `applied`, written on subvolume
  256) restored as subvolume 300 is recovered as "another root's", with no
  snapper, package or kernel step run; the same journal on its own root is
  still undone. It fails before this change (recovery runs the undo).
- `simurvan rollback` still removes the restored copy's journal (ADR
  0008, 0094): two guards for one case.
- The third-party distro (a596c92, its boot documentation, "Restore", read 2026-12-12)
  records both roots of a restore by subvolume UUID for the same reason:
  to know which root a record belongs to. Simurvan uses the subvolume id,
  which the kernel already shows for `/` and is unique among a file
  system's subvolumes. No code or text was taken from it.
