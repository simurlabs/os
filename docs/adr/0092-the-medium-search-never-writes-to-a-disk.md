# 0092. The medium search never writes to a disk

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-11
- Audit: SH-4 (high), at main 01c42c5
- Builds on: the live initramfs's medium search (`hooks/simurvan-medium`, 2026-12-01, "it must work with every USB boot maker"), [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (the live initramfs), [0025](0025-trusted-medium-and-hardware-report.md) (nothing is written to a disk before the summary is confirmed), [0089](0089-the-live-system-boots-from-the-system-image.md) (the same hook mounts the live root; not changed here)
- Does not edit 0089 in place.

## Context

When the medium is not found by its UUID (a stick that shows up after udev
settled, an ISO kept as a file, a copy of its files), the live initramfs
looks into partitions for `/boot/<UUID>.uuid` and for the `.iso` file. It
did so on the first pass, every 2 s for up to `simurvan.medium_wait`
(45 s), on removable disks and then on the machine's own (fixed) disks, and
mounted each one with a plain `mount -r`.

A read-only mount is not a mount that writes nothing:

- ext3/ext4 replay their journal on a read-only mount: the kernel's
  `Documentation/admin-guide/ext4.rst` ("ro": "ext4 will replay the journal
  (and thus write to the partition) even when mounted read only. The mount
  options `ro,noload` can be used to prevent writes"). An ext4's orphan list
  is cleaned on a read-only mount too ("orphan cleanup on readonly fs"),
  unless the block device itself is read-only (`fs/ext4/orphan.c`,
  `ext4_orphan_cleanup`: `bdev_read_only`).
- btrfs replays its log tree: btrfs(5) (btrfs-progs
  `Documentation/ch-mount-options.rst`, "nologreplay": "the tree log is
  replayed even with a read-only mount"; `rescue=nologreplay` since 5.9).
- XFS runs log recovery unless `norecovery`
  (`Documentation/admin-guide/xfs.rst`), which must be read-only.
- f2fs runs its roll-forward recovery unless `norecovery`
  (`Documentation/filesystems/f2fs.rst`: "mounted read-only (i.e., -o
  ro,disable_roll_forward)").
- ntfs3 does not replay its `$LogFile` on a read-only mount: `log_replay`
  in `fs/ntfs3/fslog.c` stops before the redo when the super block is
  read-only, and `ntfs_set_state` changes nothing then (`fs/ntfs3/fsntfs.c`).
  FAT, exFAT, UDF and ISO 9660 keep no journal.

So a live boot could write to the internal disk of a machine whose Linux
is hibernated or was shut down uncleanly; resuming that hibernation image
afterwards corrupts its file system. `tests/adr_0092_test.sh` shows it on a
loop device: an ext4 copied while mounted (`needs_recovery`) changes under
a plain `mount -r`.

What others do (read 2026-12-11, not copied):

- archiso (`mkinitcpio-archiso` b206f34, `hooks/archiso`,
  `_search_for_archisodevice`): looks for the `UUID=` device through
  mkinitcpio's `resolve_device`, which waits for `/dev/disk/by-uuid/<UUID>`
  (mkinitcpio d613b21 `init_functions`: `poll_device`, 10 s by default),
  then searches removable and then fixed partitions once, each with
  `mount -r`: the same journal replay, after a 10 s wait.
- The third-party distro's ISO (8942f19): uses archiso's hooks for the medium; its own
  early start on Qualcomm machines (`builder/qualcomm/early-startup`) waits
  for the `UUID=` device by blkid or its by-uuid link and mounts only that
  one; it never looks into other partitions.

## Decision

1. **The machine's own disks come last.** Removable disks (partitions,
   whole disks, CD drives) are looked into from the first pass. Fixed
   disks' partitions only from the last third of the wait (pass
   `passes - passes / 3`: with the default 45 s, pass 16, after about
   30 s), once a slow stick or hub has had its time. With
   `simurvan.medium_wait=0` the single pass looks at both. The ISO kept as
   a file on an internal disk (a boot loader's loopback entry) is still
   found, later.
2. **A partition is made read-only before it is mounted.** `blockdev
   --setro` on the partition, checked with `--getro`; a partition that
   cannot be made read-only is not mounted. After the look it is unmounted
   and made writable again, only if it was. The one that holds the medium
   (the `.uuid` file or the `.iso` file) stays read-only: archiso mounts it
   read-only anyway, and nothing of the live system writes to it.
3. **Each file system is mounted with its no-replay options:** ext3/ext4
   `ro,noload`; btrfs `ro,rescue=nologreplay`; XFS and f2fs
   `ro,norecovery`; ext2, FAT, exFAT, NTFS, UDF and ISO 9660 `ro`. Any
   other file system is not mounted (as before: the search only knew
   these). Never a plain `mount -r`.
4. The live initramfs carries util-linux's `blockdev`; `iso/build.sh`
   refuses a live initramfs without it.

## Consequences

- An ISO file or a file copy written to a disk whose journal still holds
  it (written just before a crash or a hibernation) is not seen until that
  system has been started again: the price of not replaying another
  system's journal.
- An ISO kept on an internal disk is found about 30 s later than before
  (unchanged for sticks, for a medium found by its UUID, and for
  `simurvan.medium_wait=0`).
- archiso's own search is not used while the hook takes over the mount
  handler; it would still replay journals if the hook were removed.
- Tested against stand-ins in dash and busybox ash, and on real loop
  devices as root for ext4 (and btrfs and XFS where the kernel has them),
  in a container and on the CI runner; not on real hardware.
