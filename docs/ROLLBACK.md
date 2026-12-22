# Updates and rollback

Simurvan never asks you to trust an update. Every update can be taken
back, automatically when it goes wrong and by one command when you change
your mind. Design: [ADR 0008](adr/0008-rollback-by-subvolume-swap.md).

## `sudo simurvan update`

1. Checks: root, no other update or pacman running, no earlier update left
   unfinished, the btrfs layout below, the snapper filter
   `/etc/snapper/filters/simurvan.txt`, at least 1 GiB free.
2. `pacman -Sy`. When the channel has moved to a newer Arch snapshot, the
   newer `simurvan-snapshot` (only the archive's server list) is installed
   first, inside a snapshot pair of its own ("simurvan update: newer Arch
   snapshot"), and the databases are synced again for the new day. Then
   every package the upgrade needs is downloaded. Nothing of the update
   has changed yet: a failure here stops it.
3. Health check *before*, so a problem the system already had is not
   blamed on the update (it is reported as a warning instead).
4. Copies the kernel files of `/boot` into the root (so the snapshot has
   them; skipped when the copy is already identical).
5. Snapshot *before* (snapper pre), then `pacman -Su` from the databases
   of step 2 (add `-y` to skip pacman's questions). An update that stops
   between the two (the boot fallback cannot be set up, the journal cannot
   be written, pacman does not start) changed nothing and deletes its
   *before* snapshot.
6. Snapshot *after* (snapper post).
7. Health check *after*: `pacman -Dk`; every installed kernel has its
   modules index (`modules.dep`), `vmlinuz` and a non-empty initramfs in
   `/boot`; every file a boot loader entry names exists; `/etc/fstab`
   mounts `/` and `/etc/passwd` has root; `pacman`, `snapper`, `systemd`
   and `simurvan` are executable and start, and so do `Hyprland` and `qs`
   when they were installed before. A program whose file is gone is a
   failure, never skipped.
8. Healthy: the snapshots of updates older than the newest
   `update.keep_snapshots` are deleted, with the other pairs simurvan
   took before them; snapper's own limits are left as they are and
   apply to the snapshots others take (ADR 0103). An update counts when
   it has both snapshots: a *before* snapshot alone (an update that
   stopped before pacman) never pushes a real update out, and goes with
   the older pairs.
   Not healthy, pacman failed, or the after snapshot could not be taken:
   everything is undone in place (`snapper undochange`, then every file of
   the changed packages copied back from the before snapshot), the
   kernel files of the before snapshot go back into `/boot`, and on a
   Limine machine the Limine binary the update put on the EFI partition
   is replaced by the one of the restored package.
   The undo puts back pacman's database and files, so it never runs
   while another pacman does: it waits up to 5 minutes for that pacman,
   then leaves the update unfinished (exit 1, the kernel from before
   still the boot default) for `sudo simurvan update --recover` or the
   next boot, which undo it once no pacman runs. A pacman counts here
   only while it holds the package database's lock
   (`/var/lib/pacman/db.lck`) in this system: a query such as
   `pacman -Q`, or a pacman in a container, does not.

A pacman someone starts while the update gets ready (between the checks
of step 1 and step 5) stops the update right before its own pacman, with
nothing changed: the *before* snapshot is deleted and the command says
to update again when that pacman is done.

`simurvan update --dry-run` lists what would be upgraded and changes nothing.

### Ctrl+C, a closed terminal, `systemctl stop`

From its journal's first line to its verdict, `simurvan update` holds
Ctrl+C (SIGINT), a hangup (SIGHUP: the terminal window closed, the SSH
link dropped) and SIGTERM. Before pacman starts, one stops the update
with nothing changed: the fallback is taken off, the journal finished,
the *before* snapshot deleted, exit 1. Once pacman has run, the update
is carried to its verdict in the same run (kept, or undone) and says the
signal came. pacman takes Ctrl+C and a hangup itself: it finishes a
transaction it is committing. A terminal that is gone does not stop the
update either: what it cannot print is dropped, and its journal and exit
code say how it ended. Design: [ADR 0120](adr/0120-ctrl-c-during-an-update-is-carried-to-its-verdict.md),
[ADR 0154](adr/0154-a-hangup-during-an-update-is-held.md).

### When an update is cut off

Power loss, a crash or a kill (SIGKILL) can stop an update anywhere. Before each step
`simurvan update` writes where it is to `/var/lib/simurvan/update/journal`
(atomically, synced to disk). At the next boot,
`simurvan-update-recover.service` reads it before anyone can log in:

| The journal says | What happens |
|---|---|
| finished, or no journal | nothing |
| started, pre-taken (pacman never ran) | closed; nothing changed. At pre-taken the *before* snapshot is deleted; one taken just before a cut at started is not named by the journal, and goes with the older pairs when updates are pruned |
| pacman, and `/var/log/pacman.log` shows pacman ran but began no transaction and ran no hook since the update started (it was still downloading), read in the boot the update started in, or in a later boot with `snapper status` showing no change under `/usr` or `/var/lib/pacman/local` since the *before* snapshot (pacman's log is not synced to disk, so a power cut can lose its last lines, ADR 0172) | closed; nothing undone, so what changed in `@` since then stays; `/boot` is put back from `@`'s copy of the kernel files from before the update, pacman's stale lock is removed and the *before* snapshot kept, as the way back if that was wrong (the prune removes it later) |
| pacman (any other case), applied, undoing | an *after* snapshot of the broken state is taken (when there is room), then everything is undone to the *before* snapshot, `/boot` included, and pacman's stale lock removed |
| verified | the update had passed its health check; kept |

An undo goes back to the *before* snapshot as a whole: everything changed
in `@` since the update started goes with it, edits made later on the
running system (in `/etc`, service data under `/var/lib`, another pacman
run) included; `/home`, `/var/log` and pacman's package cache are
separate subvolumes and stay. That is why a hangup no longer leaves an
update for the next boot (above).

The undo saves pacman's database from after the update in
`/var/lib/simurvan/update/undo-post-db` before it puts the old one back, so
an undo that is itself cut off still knows which packages' files to copy
back the next time (by then the live database is already the old one). The
file goes when the undo is done.

If the running kernel was the half-installed one, the service reboots once
into the restored kernel. It reboots only when this recovery changed what
the next boot starts (an update undone, a rollback finished, the fallback
taken off) and the running kernel has no modules on disk, and only once
for that recovery (`/var/lib/simurvan/update/rebooted-for` names it): a
machine whose kernel has no modules for another reason (a custom kernel,
a VM started with `-kernel`) is never rebooted by it. If the undo itself fails, the journal stays and
the next boot tries again; `sudo simurvan rollback N` (N is the *before*
snapshot the message names) is always available. Until then the login
screen is held at each boot whose recovery fails or times out: tty1 shows
the text login instead, with what happened and how to repair it (`sudo
simurvan update --recover`, then restart), so no desktop session writes
under `@` before the undo has finished; you log in there with your own
password. A new `simurvan update`
refuses to run until the journal is finished; `sudo simurvan update
--recover` does the same as the boot service, by hand. `simurvan doctor`
shows an unfinished update (`update`).

The journal lives in `@`, so `/etc/snapper/filters/simurvan.txt` keeps
snapper from comparing or undoing it, and `simurvan rollback` removes the
copy a snapshot carried: a restored system never inherits someone else's
half-finished update. Design: [ADR 0009](adr/0009-update-journal.md).

### When `/boot` itself is half written

The recovery service needs a machine that boots, so while an update runs
the boot default is a kernel from before it, never the files pacman is
rewriting.

With Limine (what the ISO installs, and what `sudo simurvan boot migrate`
moves an older machine to), the EFI partition holds two fixed slots,
`/simurvan/slot-a` and `/simurvan/slot-b`, each a whole kernel, microcode
and initramfs with a manifest written last. Before pacman runs, the update
fills a slot with the kernel from before it, records it in
`/simurvan/armed` and makes it the default (`LoaderEntryDefault`). Power
lost while pacman rewrites `/boot`, the next boot starts that slot,
recovery undoes the update and clears the default. A new kernel's first
boot is a trial (*New kernel (trial)*, started once through
`LoaderEntryOneShot`, with `panic=10`): a kernel that does not come up
resets, and the firmware starts the slot again by itself; one that comes
up is blessed by `simurvan-boot-check`. Design:
[ADR 0021](adr/0021-limine-bootloader.md).

When Limine's menu shows (a key held at start, or another system on the
machine), it lists *Simurvan*, *Advanced options* and the other systems, each by
its name (Microsoft's system by `limine::MICROSOFT_TITLE`). Enter on *Advanced options* opens it: *Previous kernel (A)*
and *(B)* start the system with the kernel from a slot, *New kernel
(trial)* the current kernel as its trial does, and *All drivers
(fallback)* the current kernel with every disk and keyboard driver. During
an update or a trial Limine opens it by itself to show what it is about to
start. Design: [ADR 0178](adr/0178-limines-menu-shows-simurvan-advanced-options-and-the-other-systems.md).

A machine installed before Limine and not moved still boots through
systemd-boot. There the default entry during an update is
`simurvan-fallback-<hash>.conf`: a copy of the kernel, microcode and
initramfs from before the update, on the EFI partition, with the normal
entry's options, used the same way. Design:
[ADR 0010](adr/0010-fallback-boot-entry.md).

### Kernel files in `/boot`

`/boot` is FAT, outside every snapshot, so Simurvan keeps a copy of the
kernel files in `/var/lib/simurvan/boot`. A new copy is built and checked
beside the old one and swapped in; the old one goes only once the new one
is in place, and a crash between the two renames is healed on the next run
(and a snapshot taken at that moment still restores from the old copy).
Putting kernel files back during an undo or a rollback, while the update
fallback is the boot default, goes file by file: kernel files the restored
system never had go first (unless a boot loader entry names them), then
each changed file is replaced, the one that frees the most room first, so
the EFI partition never needs room for two kernel sets at once
([ADR 0155](adr/0155-an-undo-restores-the-kernel-in-place-while-the-fallback-boots.md)).
Without the fallback armed it stages every file first, so a failure leaves
`/boot` untouched, then renames them in and removes the files the restored
system never had. Running it again after an interruption finishes the job.

## `sudo simurvan rollback N`

`simurvan rollback --list` shows the snapshots; a "before" snapshot is the
system just before an update. `sudo simurvan rollback N` makes snapshot N
your whole system (everything except `/home`, `/var/log`, the package
cache and app and service data, below) from the next boot. The current
system is kept as the subvolume `@.broken-<time>`.

### App and service data is never rolled back

What apps and services write at run time is data, not system: a database
cluster, container images and volumes, virtual machine disks, model
files, mail. Under `/var/lib`, `/var/opt`, `/var/spool` and `/srv`,
everything pacman's database does not list as a package's file (less
pacman's own database, `/var/lib/simurvan` and `/var/lib/dkms`) is data;
the rule names no app, so it covers every app. Package files there, and
`/usr`, `/etc` and the kernel, go back as before.

- Each data place (`/var/lib/docker`, `/var/lib/postgres/data`,
  `/srv/www`) is its own btrfs subvolume inside `@`, made at boot before
  any service starts (`simurvan-appdata.service`): snapshots of the root
  do not hold it, so they stay small.
- Package files are never inside a data place: a directory holding a path
  a package lists is part of the system. A data place a package takes
  over later (its package was removed while it held data, then installed
  again) is turned back into a plain directory of the system at the next
  boot, before any service; its own data places become subvolumes again.
  Until that boot `sudo simurvan update` waits and says why: its snapshot
  would not hold the package's files.
- `sudo simurvan rollback N` says how many data places move, and names
  data a newer version of its app wrote than snapshot N has (that app may
  refuse to open it; `sudo simurvan update` brings the newer version
  back). The data moves to the restored system as the machine shuts down,
  after every service has stopped: one rename per place, whatever its
  size. After a power cut before that, the restored system's first boot
  moves it before any service starts.
- The undo of a failed update keeps what services wrote during the update
  (`/etc/snapper/filters/simurvan-data.txt`, written before every undo).
- When data stays in `@.broken-<time>` (the move could not happen, or the
  rollback was made before this version), `simurvan doctor` says so.
  `sudo simurvan rollback --bring-back [@.broken-<time>]` moves it in at
  the next boot, before any service; what the system wrote in the same
  place since is kept beside it as `.NAME.simurvan-kept-<id>`. Each kept
  root has its own record (`/.snapshots/.simurvan-carry.d/<id>`), so
  doctor names every one whose data waits; `--bring-back` waits until a
  rollback's restart, and a rollback puts a bring-back not yet done back
  on hold (it says so). A kept copy is data like any other place, so a
  later rollback moves it too. A snapshot's empty stand-in for a place no
  kept root has data for is removed at the move or at boot, so the app
  can make its data there again. The last move's report is
  `/var/lib/simurvan/appdata/last-carry`.

Design: [ADR 0260](adr/0260-app-data-survives-rollback-and-undo.md).

The boot entries go with it: N's own kernel boots through the normal
entry (no update fallback stays the default), and on Limine the entries'
command lines follow N's own records. A display fallback (`nomodeset`) or
a driver's kernel arguments that Simurvan added after N are taken out,
and the ones N's records want are put back. Parameters you set yourself
stay as they are. Your own options and menu entries in
`/etc/simurvan/boot/limine.d/` are N's too: the menu is written from N's
drop-ins, not from those of the system you rolled back from
([ADR 0131](adr/0131-an-update-never-stops-for-what-cannot-stop-the-boot.md) d9). On Limine the two "previous" slots and the removable
path's known-good config get N's kernel too: the kernels they held belong
to the system you rolled back from, whose modules N does not have
([ADR 0101](adr/0101-after-a-rollback-every-way-to-boot-starts-the-restored-kernel.md)).

Restart right after the rollback. Until then the system you rolled back
from is still the one running, while `/boot` already holds N's kernel: a
kernel or initramfs it installed or rebuilt now would be what N boots,
without N's modules. So until the restart pacman refuses every
transaction (`00-simurvan-rollback-pending.hook`), and `simurvan update`
and a second `simurvan rollback` refuse too, each saying to restart. The
marker they read, `/run/simurvan/rollback-pending`, is gone after the
restart. `mkinitcpio` or a DKMS build run by hand is not stopped: leave
them until after the restart.

### When a rollback is cut off

A power cut or a kill can stop a rollback anywhere, and the machine
still boots. Before anything changes it writes a journal into
`@snapshots` (`/.snapshots/.simurvan-rollback`, which the swap leaves in
place) and makes the update fallback (the Limine slot, or the
systemd-boot fallback entry) the boot default, so the files in `/boot`
are never what starts while they are rewritten. The copy of N is made
beside `@` (`@.rollback-<id>`), gets the fallback kernel's modules when
it has none, and is swapped with `@` in one atomic step: there is never a
moment without `@`. Only then do N's kernel files go into `/boot`, and
one write of the boot default makes N's own kernel the one that starts.

At the next boot `simurvan-update-recover.service` reads the journal: a
rollback cut off after the swap is finished (snapshot N is your system),
one cut off before it is taken back (your system is as it was; run the
rollback again). `sudo simurvan update --recover` does the same by hand;
`simurvan rollback` and `simurvan update` wait until it has. Design:
[ADR 0094](adr/0094-a-rollback-cut-off-anywhere-still-boots.md).

## The layout it needs

```text
@            /             the system
@snapshots   /.snapshots   snapper's snapshots of @
@home        /home
@log         /var/log
@pkg         /var/cache/pacman/pkg
```

All mounted by `subvol=`, never `subvolid=`. The Simurvan ISO sets this up;
`simurvan doctor` checks it (`rollback`).

## If the machine does not boot

From the Simurvan ISO (or any Arch ISO), booted in UEFI mode on the same
machine:

```sh
mount -o subvolid=5 /dev/<root-partition> /mnt
ls -a /mnt/@snapshots                  # pick a number N
```

If `/mnt/@snapshots/.simurvan-rollback` is there, a `simurvan rollback`
was cut off and its journal is still waiting to be finished: do not
restore by hand. Boot the installed system (any entry of the boot menu)
and let `simurvan-update-recover.service` finish or take it back, or run
`sudo simurvan update --recover`, then use `simurvan rollback`. Otherwise:

```sh
mv /mnt/@ /mnt/@.broken
btrfs subvolume snapshot /mnt/@snapshots/N/snapshot /mnt/@
# The snapshot holds the update journal as it was when it was taken (an
# update's after snapshot says the update is still unfinished): remove it,
# or the first boot would undo that update as well.
rm -f /mnt/@/var/lib/simurvan/update/journal
mount /dev/<efi-partition> /mnt/@/boot  # put its kernel back
cp /mnt/@/var/lib/simurvan/boot/* /mnt/@/boot/
```

Then put the boot menu back to the restored kernel. With Limine
(`/mnt/@/boot/limine/limine.conf` exists), clear what an update or a
kernel trial may have left: the boot variables, which can name a slot
holding another kernel than the restored one, and the markers:

```sh
for v in LoaderEntryDefault LoaderEntryOneShot; do
  f=/sys/firmware/efi/efivars/$v-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
  [ -e "$f" ] && chattr -i "$f" && rm "$f"
done
rm -f /mnt/@/boot/simurvan/armed /mnt/@/boot/simurvan/trial \
      /mnt/@/boot/simurvan/trial-failed
```

With systemd-boot, an update cut off while it ran leaves its fallback
entry (`simurvan-fallback-*`, the kernel from before that update) as the
default, and `/boot/simurvan-fallback/armed` says so. If that file is
there, set the default back to the entry its `previous=` line names (none:
the one in `loader.conf`) and remove it:

```sh
a=/mnt/@/boot/simurvan-fallback/armed
if [ -e "$a" ]; then
  bootctl --esp-path=/mnt/@/boot set-default "$(sed -n 's/^previous=//p' "$a")"
  rm "$a"
fi
```

Finally:

```sh
umount -R /mnt && reboot
```

`simurvan rollback` does all of this itself. Even if the journal is not
removed, recovery leaves alone a journal written on another root, so a
root restored from a snapshot is not moved further back
([ADR 0095](adr/0095-an-update-journal-belongs-to-the-root-that-wrote-it.md)).

## Cleaning up

Old roots stay until you delete them. Run `simurvan doctor` first: while
`app-data` warns, the old root still holds data that was not moved, and
`btrfs subvolume delete` refuses one that holds a data subvolume.

```sh
sudo mount -o subvolid=5 /dev/<root-partition> /mnt
sudo btrfs subvolume delete /mnt/@.broken-<time>
sudo umount /mnt
```

## Back to the system as installed

The installer's last step, once the new system is verified, takes a snapper
snapshot of `/` described "Simurvan as installed", with no cleanup
algorithm (snapper never removes it) and the kernel backup a rollback needs.
`simurvan rollback --factory` rolls back to it the same way as
`simurvan rollback N`: the current root is kept as `@.broken-<time>`, and
`/home` (its own subvolume) is not touched. Systems installed before this
have no such snapshot; the command says so.
