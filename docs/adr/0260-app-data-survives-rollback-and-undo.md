# ADR 0260: App and service data survives a rollback and an undone update

- Status: proposed (2026-12-22)
- Date: 2026-12-22
- Builds on: ADR 0008 (rollback by subvolume swap), ADR 0009 (the update journal), ADR 0094 (a rollback cut off anywhere still boots), ADR 0095 (an update journal belongs to the root that wrote it)
- Amended: 2026-12-22 (one carry record per kept root, audit A3); 2026-12-22 (package files never inside a data unit, audit A4); 2026-12-22 (stand-ins with no data to come removed, kept copies carried, audits A1 and A2)
- Changes: `simurvan rollback` (a carry record before the swap, what it says about data, `--bring-back`), the undo of a failed update (a snapper filter of data), a new boot and shutdown service `simurvan-appdata.service`, `simurvan doctor` (`app-data`), the end-to-end test

## Context

Saman (2026-12-22 02:27): the data of apps and services is rolled back
with the system. The btrfs layout has `@` (`/`), `@home`, `@snapshots`,
`@log` (`/var/log`) and `@pkg` (`/var/cache/pacman/pkg`), so everything in
`/var/lib` (database clusters, container images and volumes, virtual
machine disks, model files), `/srv`, `/var/spool` and `/var/opt` lives in
`@`. `simurvan rollback N` replaces `@` with a copy of snapshot N and keeps
the old root as `@.broken-<id>`: every write since snapshot N, days of a
database's work, vanishes from the running system without a word, and
the person is not told it is in `@.broken-<id>`. The undo of a failed
update (`snapper undochange pre..post`) takes back every file anything
wrote during the update window, a service's included. Snapshots of `@`
also pin every block of that data, so a container store that churns
fills the disk through old snapshots.

He asked for a permanent fix for every app and service, not a list of
databases: principled, efficient, and transparent.

## Decision

1. **The rule.** Under the data roots `/var/lib`, `/var/opt`,
   `/var/spool` and `/srv` (FHS: variable state of apps, and data the
   machine serves), every path pacman's local database lists as a
   package's file or directory is *system state*, and so are three records
   that only mean something beside the package versions they came with:
   `/var/lib/pacman` (the database itself), `/var/lib/simurvan` (this
   system's own records) and `/var/lib/dkms` (modules built for the
   installed kernels). Everything else there is *data*: what apps and
   services create at run time. The unit of data is the topmost path no
   package lists, an entry of a data root or of a package's directory
   below one (`/var/lib/docker`, `/var/lib/postgres/data`, `/srv/www`).
   pacman's database is the truth of ownership, as for `pacman -Qo`; the
   rule names no app, so it covers apps that do not exist yet. Paths
   mounted from elsewhere are not in `@` and are left alone; a directory
   with a mount further down is not one unit, each of its entries beside
   the mount is. System state
   (`/usr`, `/etc`, `/boot`'s kernel copy, package files anywhere, the
   three records) goes back with a rollback and an undo as before.
2. **Each data unit is its own subvolume nested in `@`.**
   `simurvan-appdata.service` runs `simurvan rollback --data-at boot`
   before `sysinit.target`, so before any ordinary service starts: every
   directory unit that is not yet a subvolume gets one beside it
   (`.NAME.simurvan-new`), a reflinked copy (`cp -aT --reflink=auto`, a
   metadata copy on btrfs; the No_COW attribute of a database's directory
   is set on the copy first, or its reflinks would fail), the copy is
   synced, then one `renameat2(RENAME_EXCHANGE)` makes the subvolume the
   unit and the old tree goes. A snapshot does not descend into nested
   subvolumes, so root snapshots stop holding data (they stay small), and
   `snapper undochange` never sees it. This needs no journal: a cut-off
   leaves a `.NAME.simurvan-new` that is a subvolume (an unfinished copy;
   the unit is untouched) or one that is not (the old tree after the
   exchange), and the next boot removes it and goes on. Existing machines
   move in place at the first boot after `simurvan update` brings this
   version (the package enables the service); a fresh install starts with
   no data, and each unit becomes a subvolume at the boot after it first
   appears. A unit that holds subvolumes of its own (a container store on
   btrfs's own storage driver) stays as it is, said by the service: a copy
   would turn them into plain directories.
3. **An undone update keeps the data.** Before `snapper undochange`, the
   undo writes the snapper filter `/etc/snapper/filters/simurvan-data.txt`
   (snapper(8), FILTERS: each line is an `fnmatch` pattern with
   `FNM_LEADING_DIR`, applied to every comparison snapper makes, cached
   ones included) with every data unit of the live root and of the pre
   snapshot, by what either package database lists, and itself. So the
   data stays as the update window left it, subvolume or not, at no cost:
   nothing is copied. Package files are still put back whole from the pre
   snapshot (`pkgfiles`), which never touches a path no package lists.
4. **A rollback carries the data to the restored root.** Before its swap,
   `simurvan rollback` writes a carry record (`/.snapshots/.simurvan-carry.d/<id>`,
   one per kept root, in `@snapshots`, which no rollback replaces; see the
   amendment) with its id and the
   `boot_id`. The data units move from the kept root into `@` while the
   machine shuts down: the same service's stop runs after every ordinary
   service has stopped (they are ordered after `sysinit.target`, the
   service before it), so nothing writes them. On the boot the update
   that brought the service was installed in, it is enabled but not
   running, so `simurvan rollback` starts it (its start does nothing
   outside early boot: `sysinit.target` is already active) and its stop
   runs at this shutdown. A subvolume moves by one
   rename across subvolumes (`btrfs_rename` allows a subvolume root to),
   O(1) whatever its size; a unit not yet a subvolume (made since the
   boot) is reflinked into a new subvolume. In a snapshot taken after the
   units became subvolumes, each unit is btrfs's empty stand-in for a
   nested subvolume (inode 2, `BTRFS_EMPTY_SUBVOL_DIR_OBJECTID`): btrfs
   refuses to rename it, and an exchange with it aborts the transaction
   and leaves the filesystem read-only, so it is only ever removed with
   `rmdir` (`btrfs_unlink_subvol`), never set aside, exchanged or made a
   subvolume. Until its data comes, nothing can write into it, so a
   service cannot start a second copy of its data beside the real one.
   A copy of the unit from an older snapshot is set aside first and
   removed once the unit is in place (snapshot N still has it). Each step is recorded before it is taken, so
   a cut-off is finished by the next run. After a power cut before the
   shutdown, the restored root's first boot does it before any service,
   when `journalctl --list-boots` says the boot before it was the
   rollback's; the record notes that boot before it moves anything, so
   when that early carry is itself cut off (no service ran either) the
   boot after finishes it. An early carry that ends with a place left, or with an error
   clears the note, since services start next. At any later moment the restored system may have written in
   those places, so nothing moves on its own; `simurvan doctor` says so,
   and `sudo simurvan rollback --bring-back` moves them at the next boot,
   keeping what the restored system wrote beside each one as
   `.NAME.simurvan-kept-<id>`. The same command brings in the data of a
   kept root made before this decision (`--bring-back @.broken-<id>`).
5. **Data a newer app version wrote.** A unit belongs to the package that
   lists the nearest directory above it below its data root, else to the
   package named as its first part (`/var/lib/docker`: docker). When that
   package is newer in the root being replaced than in snapshot N
   (pacman's version order, `vercmp`), `simurvan rollback` says so before
   the reboot, names both versions and says that `sudo simurvan update`
   brings the newer one back; the carry's report and `simurvan doctor`
   say it again. The data is never changed or deleted for it: a database
   server refusing a newer data directory is told plainly instead of
   finding it silently replaced by an older copy.
6. **Transparency.** `simurvan rollback` says how many data places move
   and when; the undo says the data was kept; the service writes what it
   moved, set aside or left by design to the journal, and what it could not do to
   the console too (it runs at every boot, which goes from the firmware's
   logo straight to the login screen, ADR 0180); the last carry's report is
   `/var/lib/simurvan/appdata/last-carry`; `simurvan doctor`'s `app-data`
   row warns while a kept root holds data that was not carried, with the
   one command that brings it in. Nothing deletes `@.broken-<id>` on its
   own, and `btrfs subvolume delete` refuses one that still holds a data
   subvolume.

## Options weighed

- **Top-level subvolumes for a list of data directories** (a subvolume
  each for docker, libvirt, postgres, mysql, ollama, mounted by fstab):
  O(1) and common, but a hand list. An app not on it is still rolled
  back, and every new app means a new release and a migration.
- **One persistent `@var` or `@varlib` subvolume**: covers everything,
  but `/var/lib/pacman` and every package's file under `/var/lib` would no
  longer roll back with the packages; pacman's database out of step with
  `/usr` breaks the machine. Moving the database elsewhere breaks every
  tool that expects it there.
- **Carry by copy at every rollback** (no subvolumes): generic, but every
  rollback walks and reflinks every file of every store (minutes for a
  container store with millions of files, at shutdown), and snapshots
  keep pinning the data.
- **`snapper undochange` restricted to package files** (passing the
  changed package files on the command line): fixes the undo only, and a
  full upgrade changes more paths than one command line holds.
- **Chosen: the rule above, units as nested subvolumes, the snapper
  filter for undo, and the carry at shutdown.** Generic by pacman's
  ownership, O(1) per rollback once a unit is a subvolume, smaller
  snapshots, the undo costs nothing, every step cut-off safe, and the
  rollback's own swap and recovery (ADR 0094) unchanged.

## Consequences

- Rolling back no longer restores old app data. A person who wants a
  database as it was at snapshot N reads it from the snapshot's place in
  the kept root or restores it with the app's own tools; the data in the
  snapshots taken before this decision is still there.
- Caches that packages' hooks build under `/var/lib` (a catalog, an
  index) are carried like any data; their hooks build them again on the
  next change of their packages.
- The first boot after the update makes every existing unit a subvolume:
  a metadata walk of each store, once. A unit with subvolumes of its own
  is left inside the root and is carried by nothing; the service names
  it at every boot.
- The data written between `simurvan rollback` and the shutdown is in
  the kept root until the shutdown moves it, and is carried with the rest.
- Not checked on real hardware or a real session: the rule, the
  conversion, the undo filter and the carry are tested on stand-in btrfs
  trees (every cut-off point of the conversion and the carry) and in the
  aarch64 VM end-to-end test (app data written during an undone update and
  after a rolled-back snapshot is kept, and becomes a subvolume).

## Amendment (2026-12-22, audit A3): one carry record per kept root

The first version kept one carry record, `/.snapshots/.simurvan-carry`.
Two paths replaced it while it still waited: `--bring-back @.broken-<older>`
run after a rollback and before its restart (the shutdown carry was then
off, the next boot carried the older root, and the newest data stayed in
`@.broken-<id>` with no record; doctor passed), and a second rollback
while an earlier one's data still waited (its kept root was no longer
recorded). Both lost track of data silently.

- **One record per kept root**, `/.snapshots/.simurvan-carry.d/<id>`
  (`<id>` the rollback's, a UTC stamp). `begin` and `--bring-back` write
  only their own kept root's record; nothing replaces another's. A record
  is removed only when its kept root holds no data unit (or its rollback
  was taken back). A record found at the first version's place is moved
  into the directory (one rename) the first time root reads the records;
  one that cannot be parsed moves as `v1` and is said as unreadable. The
  record's format is version 2; a version 1 record keeps its version and
  the copy name it used (`.NAME.simurvan-carry`), so a carry it began and
  could not finish is finished from that copy.
- **Carry** looks at every record, oldest rollback first, and moves each
  whose time it is by the rules above (the rollback's own at its
  shutdown or first boot; one asked for at the next boot). One kept root
  failing does not stop the next, and each has its own temporary copy
  name (`.NAME.simurvan-carry-<id>`), so a later one never takes an
  earlier one's copy for its own; a copy placed later than planned sets
  aside what took its place since. Oldest first, so when several are asked
  for at once the newest data ends in place and the rest is kept beside
  it. The report has one part per kept root carried in that boot (a
  `boot=` line; an earlier boot's report is replaced).
- **`--bring-back` is refused while a rollback waits for its restart**
  (ADR 0100's mark), and while an update or rollback holds the update
  lock (a rollback holds it from its record to that mark, so a bring-back
  cannot slip in between): that rollback's data moves as the machine shuts
  down, and a bring-back asked for now would put older data on top of it
  at the next boot. Without a name it takes the newest kept root whose
  data waits.
- **A rollback puts a bring-back asked for and not yet done back on
  hold** (the record stays, no longer asked for), and says so with the
  command: at the next boot it would put that older kept root's data in
  place of what the rollback carries. It never refuses the rollback,
  which may be how the person gets a working system back.
- **Doctor** names every kept root whose data waits, each with its
  `sudo simurvan rollback --bring-back @.broken-<id>` line, then those
  asked for, then the one moving at this shutdown; an unreadable record is
  named by its path.
- Cut-off safe and idempotent as before: each record is written with one
  rename, and each step of a carry is recorded in its own record before it
  is taken.
- Tests: the audit's case (a bring-back before a rollback's restart is
  refused and the newest data lands), a bring-back keeping every other
  record, a rollback keeping an earlier one's waiting record, a rollback
  putting a bring-back on hold, a bring-back refused while a rollback
  runs, two kept roots carried in one boot (newest in place; one failing
  neither stops the other nor loses its copy), the first version's record
  taken in (also one that is not text, and one whose carry was cut after
  its copy), the
  report keeping every kept root of one boot, and doctor naming every
  waiting kept root.

## Amendment (2026-12-22, audit A4): package files are never inside a data unit

A unit stayed a subvolume for good once it was one. When its package was
removed while the directory still held data (`pacman -R` leaves such a
directory, and nothing lists it, so it became a unit and a subvolume at
the next boot) and the package was installed again, its files landed
inside that subvolume. No root snapshot holds a nested subvolume, so an
undone update of the package put its database back and left its files as
the update wrote them, and `pkgfiles`' plan skipped the missing files
without a word; a rollback left them behind the snapshot's stand-in. The
same held for a package that starts listing a path inside a unit that is
still a plain directory: the whole directory was the unit.

- **The rule, sharpened.** A directory that holds a path a package lists
  is system state like that path, whether or not it is listed itself.
  A unit is the topmost path that no package lists *and* that holds
  nothing a package lists, so package files are never inside one.
- **A unit a package took over goes back into `@`** at the next boot,
  before any service and before units are made (`settle`): a plain
  directory beside it (`.NAME.simurvan-plain`), a reflinked copy
  (`cp -aTx`, so it never reaches past that subvolume), synced, then one
  `renameat2(RENAME_EXCHANGE)` makes the copy the unit, and the old
  subvolume is deleted. The unit is whole at every moment a service could
  start: the subvolume as it was until the exchange, the copy from it on.
  Then the directory's own data entries become units like any other;
  none is made inside a subvolume that could not go back. Deepest first,
  so one inside another is plain before the outer one is copied. At
  boot, because no service writes there then; while services run, a copy
  could miss what they write. Cut-off safe from what is on disk: a
  `.NAME.simurvan-plain` that is not a subvolume is an unfinished copy
  and is made again; one that is a subvolume is the old unit after the
  exchange and is deleted. Running it again changes nothing.
  One that holds subvolumes of its own, or has something mounted inside
  it, stays as it is: its nested subvolumes would have to move one by
  one, and a failure between two moves would leave services a unit with
  part of its data; a copy would not hold a mount's place. The boot says
  why on the console and in `/var/lib/simurvan/appdata/not-returned`.
  - *Options weighed:* splitting the subvolume in place (moving the
    package's paths out and leaving the data in) is not possible on
    btrfs, which renames only a subvolume's root across subvolumes, so
    each data entry needs a copy either way; snapshotting nested data
    subvolumes with the root would bring data back into rollbacks.
    Copying once into a plain directory and letting the usual step make
    the units again costs a second reflinked copy of that data, once,
    for a rare event, and reuses the step every boot already runs and
    the tests already cover.
- **Until that boot, `simurvan update` waits**: before its pre snapshot
  it looks for a subvolume at a path that is system state (by the
  subvolume root's own inode number on a device other than its
  parent's; no program runs), and stops with the places and "restart,
  then update", or, for one the boot could not return, its reason (a
  mount inside it, or what the boot wrote).
  The pre snapshot must hold every file an undo puts back.
- **An undo never skips a missing package file without a word.** After
  putting back everything it can, `pkgfiles::restore` fails when the pre
  snapshot lacks a file of a package being put back because the nearest
  directory above it is btrfs's stand-in for a nested subvolume, naming
  the files; a file simply deleted by hand (its directory is there) is
  still skipped, as before.
- Tests: the audit's case (a package removed with data left, installed
  again, a boot, then an undone update puts its file back), a directory
  holding a listed path is not a unit, a taken-over unit with a data
  directory and a nested subvolume goes back into `@` (the nested one
  moved, not copied) and the next run changes nothing, the same cut off
  at every step and finished by the next run, a return failing before its
  exchange leaving the unit whole with no unit made inside it, one
  holding subvolumes and one with a mount inside staying and saying so
  (and returned once that is cleared), the update naming what clears each
  place, an update waiting while a
  subvolume holds package files, the files a snapshot lacks named by the
  undo instead of skipped, and the restore failing after putting back the
  rest. Not checked on a real btrfs filesystem: `cp -x` at a nested
  subvolume and the exchange of a subvolume with a plain directory rest
  on coreutils' and btrfs's documented behaviour, as the stand-in models
  them.

## Amendment (2026-12-22, audits A1 and A2): no stand-in left with no data to come; what a carry kept is data

A1: a snapshot holds an empty, read-only stand-in where a unit was its own
subvolume. The carry removed a stand-in only when the kept root had data
for that unit, so a unit the replaced root no longer had (its app removed
it, or the person dropped it to make it again) left the stand-in in the
restored root for good: the app could not write there, and settle said
"its data is in a kept root" at every boot with no record and nothing in
the report.

- After a carry that replaces (the shutdown carry, or the restored
  root's first boot), every stand-in of a unit the kept root does not
  have is removed (`rmdir`, the only call that may touch one; a rename or
  exchange of one aborts the filesystem's transaction).
- At boot, settle removes a stand-in when no carry record waits and none
  is unreadable (a record closed, or a root from before carries), and
  says so; while a record waits, the stand-in stays and is named as
  before, since its data comes with that carry.

A2: the unit walk skipped every name holding `.simurvan-`, so what a
`--bring-back` kept for the person (`.NAME.simurvan-kept-<id>`) was never
a unit: not carried by the next rollback, not a subvolume, not in the undo
filter. It left the running system for the next kept root with nothing
saying so. Only the names this module makes for its own work
(`-new`, `-plain`, `-carry`, `-carry-<id>`) are skipped now; a kept copy
is a unit like any other.

- Tests: the audit's two cases (a dropped unit's stand-in after a
  rollback; a kept copy surviving a second rollback), settle removing a
  stand-in only once no record waits, and which names are the module's
  own. Not checked on a real btrfs filesystem: the stand-in's inode
  number and `rmdir` being the only way to remove it rest on btrfs's
  documented behaviour, as the stand-in models them.
