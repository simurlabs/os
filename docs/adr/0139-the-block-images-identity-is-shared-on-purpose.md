# 0139. The block image's identity is shared by every install from one ISO, on purpose

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Answers the question [0087](0087-the-new-system-is-one-block-image.md) decision 4 left to part 2 (whether two machines' subvolume UUIDs need changing); builds on [0088](0088-step-7-writes-the-block-image.md) decision 2 (`btrfstune -M`). Edits neither.
- Audit IC-16 (info). Documentation only: no code changes.

## Context

An install from the block image (0087, 0088) writes the same file system
to every machine installed from one ISO, then gives it a file system UUID
of its own with `btrfstune -M` (the superblock only). Everything else the
image's build derived is the same on every such machine:

- the image's file system UUID, kept as the `metadata_uuid` in the
  superblock and in every metadata block
  (`simurvan_install_core::root_image::uuid`: package set and time);
- the device's UUID (`root_image::device_uuid`; `UUID_SUB` in `blkid`);
- the chunk tree's UUID (mkfs.btrfs's `DETERMINISTIC_SEED`);
- the UUIDs of the subvolumes the image carries, `@`, `@home`,
  `@snapshots`, `@log` and `@pkg` (`iso/reproducible/mkfs-seed.c`).

What each machine has of its own: the file system UUID every tool and
`fstab` uses (`root=UUID=`, `/dev/disk/by-uuid/`), and every subvolume
made on it later, snapper's snapshots included (the kernel gives each a
random UUID). An install that falls back to copying files (0088) makes its
file system on the machine, and nothing in it is shared.

The audit asked whether this matters for `btrfs send`/`receive` and for
two such disks attached to one kernel, and suggested `btrfstune -u` for
random subvolume UUIDs.

## Decision

1. **Kept as it is.** The image stays byte for byte the same for every
   machine (0087's reproducibility, and the medium's signed manifest that
   checks it, 0097); nothing after the write changes the shared UUIDs.
2. **No `btrfstune -u`.** btrfstune(8) has no option for subvolume UUIDs:
   `-u`/`-U` change the file system UUID by rewriting every metadata block
   (an interrupted change leaves the file system unmountable until it is
   run again), and `-m`/`-M` are the superblock change 0088 already makes.
   The only way to give `@home` another UUID is a new subvolume (a
   snapshot of it, then swapped in), which is not worth its risk at
   install time for what follows.
3. **What it means, written down here:**
   - *send/receive:* `btrfs send` takes only read-only subvolumes, which
     on an installed machine are its own snapshots with their own UUIDs;
     an incremental stream names its parent by that snapshot's UUID, and
     `btrfs receive` finds the parent by the `received_uuid` it recorded.
     Streams from two machines therefore do not mix on one backup disk.
     What the two share is each snapshot's *parent UUID* (the UUID of
     `@home` it was taken from): a tool that groups snapshots by the
     subvolume they came from, run on one file system holding snapshots
     from both machines, would take them as one subvolume's.
   - *two such disks in one machine:* their file system UUIDs differ, so
     the kernel sees two file systems; both carry the `METADATA_UUID`
     feature with the same metadata UUID and device UUID, the case the
     kernel's device scan treats specially. Not tested yet; a VM with two
     installed disks attached is the test that would show it.
   - *`UUID_SUB`:* the same on every such disk; nothing in Simurvan reads
     it, and `/dev/disk/by-uuid/` uses the file system UUID.

## Consequences

- Nothing changes on any machine; this ADR is the note 0087 decision 4
  promised.
- Someone backing up two Simurvan machines to one btrfs disk with a tool
  that keys on parent UUIDs gives each machine its own target directory or
  disk.
- Open: the two-disk VM test above, before the kernel's handling of two
  disks sharing a metadata UUID is relied on.
