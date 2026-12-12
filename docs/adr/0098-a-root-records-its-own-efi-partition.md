# 0098. A root records its own EFI partition, and rescue pairs them by it

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix IC-4 (medium). Builds on [0027](0027-image-install-rescue-and-verified-boot.md) D (the repair from the ISO), [0023](0023-dual-boot-free-space-and-boot-look.md) decision 1 (installing in the free space), [0054](0054-a-finished-install-is-never-free-space.md) (a finished install's partitions are in use like any other).
- Decided by Saman, 2026-12-12: "record ESP PARTUUID in /etc/simurvan/esp at install; rescue reads it; ambiguous -> refuse".

## Context

A finished install's partitions are named `Simurvan EFI` and `Simurvan`
and are used like any other (0054), so a disk with one Simurvan and
another gap of at least 20 GiB takes a second free-space install: two
`Simurvan EFI` and two `Simurvan` partitions on one disk. The repair
(`rescue::parse`) paired each root with the *first* `Simurvan EFI` on its
disk. In the second install's repair, *Repair the boot loader*
(`simurvan boot limine-update`, then `config`) wrote Limine and kernels to
the first install's ESP: it damaged the working system while "repairing"
the broken one, which stayed broken.

## Decision

1. **The install records it.** Step 8 (*Configure the system*) writes the
   new ESP's partition GUID, lowercase, one line, to `/etc/simurvan/esp`
   in the new root (the same `blkid -s PARTUUID` read that gives the
   firmware entry its partition, audit IL-09). When that GUID cannot be
   read, nothing is recorded; nothing is guessed.
2. **The repair reads it.** The repair lists every `Simurvan EFI`
   partition on the root's disk with its PARTUUID (`lsblk ... PARTUUID`),
   unlocks and mounts the root's subvolumes, reads `/etc/simurvan/esp`
   there, and mounts at `/boot` only the ESP with that GUID.
3. **Ambiguous is refused.** No ESP is mounted, the root is let go again
   and the repair says why, when the record names no `Simurvan EFI` on the
   disk, when it is not a partition GUID, or when there is no record (an
   install from before this ADR) and the disk has more than one
   `Simurvan EFI`. The other install's ESP is never touched. A root with
   no record on a disk with exactly one `Simurvan EFI` is paired with it,
   as before.

## Consequences

- Installs from before this change repair as before on a disk with one
  Simurvan; with two, the repair refuses and says that the system does not
  record its ESP. Adding the line by hand (the ESP's PARTUUID, from
  `lsblk -o PATH,PARTUUID`) lets it repair.
- Nothing else reads `/etc/simurvan/esp` yet. `simurvan boot` on the
  running system uses the ESP mounted at `/boot`, as before.
- Refusing a second install on a disk that holds a finished one, or giving
  each install's partitions their own names, were the alternatives; both
  change the install itself, and neither helps an install already made.
