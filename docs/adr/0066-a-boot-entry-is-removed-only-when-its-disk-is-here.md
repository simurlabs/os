# 0066. A Simurvan boot entry is removed only when its disk is here and its partition is not

- Status: accepted (2026-12-06, Saman); bug fix found by the 2026-12-06 code audit (IL-09)
- Date: 2026-12-06
- Amends: decision 2 of [0031](0031-firmware-boot-entry.md) (an entry on a partition GUID the machine no longer has is removed)

## Context

ADR 0031 decision 2 removes Simurvan's firmware entries that name a
partition GUID the machine no longer has. "No longer has" was read as
"`lsblk` does not list it now". A partition on a disk that is unplugged
during the install (an external SSD with another Simurvan install on it)
is not listed either, so that install lost its boot entry, though the
same decision says Simurvan's entries on a partition that still exists
(another disk's install) are kept. A firmware entry names its partition
by GUID only; nothing in it says which disk the partition is on, so a
partition missing from `lsblk` cannot by itself tell an unplugged disk
from a removed partition.

## Decision

1. **Removed only when its disk is here and its partition is gone.** A
   Simurvan entry (by its loader path, ADR 0031 decision 1) is removed
   when its partition was on the disk being installed to before the
   install changed it, and is not on the machine when the entry is
   registered. That disk is here by definition, so the partition was
   removed (an erased disk, a reclaimed unfinished install).
2. **An entry whose disk is not known to be here is never touched.** One
   whose partition the install never saw on its disk (an unplugged disk,
   or a disk whose partitions were removed outside the install) is kept:
   a stale entry costs a line in the firmware's menu, a removed one costs
   an install that no longer starts.
3. **The disk's partitions are read before anything is removed, or the
   install stops.** Step 1 lists them (`lsblk -l -n -o PARTUUID <disk>`)
   right after the leftovers of an earlier run are released. A failing
   read stops step 1 with lsblk's error, as its other reads of the disk do
   (audit IL-07), before the disk is touched; it is never taken as an
   empty list.
4. **Unchanged:** other systems' entries are never touched; this
   install's own entry left out of `BootOrder` is written again first;
   when the partitions on the machine cannot be listed at step 10,
   nothing is removed.

## Consequences

- Step 1 reads the partition GUIDs of the install's disk before anything
  is removed, and step 10 passes them to `firmware::register`, which
  takes them as a fifth argument.
- A dangling entry left by a disk erased outside the installer, or by an
  earlier failed run of the installer that had already erased the disk,
  stays until the person removes it in the firmware's setup or with
  `efibootmgr`; the firmware skips an entry whose partition it cannot find.
- Tests: `firmware.rs` keeps an entry on a partition no disk lists now
  that was not on the install's disk (and one on a partition that was
  there and still is), and removes the same entry when its partition was
  on the install's disk; `steps.rs` runs a whole erase install with an
  old Simurvan entry on the disk's old EFI partition (removed) and one
  on an unplugged disk's (kept), the partitions read before `wipefs`.
  The keeping tests fail on the code before this ADR.

## Rollback

Reverting the code brings back the removal of entries on unplugged
disks. Nothing written under this ADR needs undoing.
