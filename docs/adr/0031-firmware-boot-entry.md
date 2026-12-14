# 0031. The firmware boot entry is matched by partition and read back

- Status: accepted; decision 4 superseded by [0058](0058-the-install-finishes-and-the-report-names-the-driver.md) (a refused entry beside another system is a note, and the install finishes); decision 2 amended by [0066](0066-a-boot-entry-is-removed-only-when-its-disk-is-here.md) (a Simurvan entry is removed only when its partition was on the install's disk and is gone)
- Date: 2026-12-02

## Context

The installer copies Limine to `\EFI\simurvan\BOOTX64.EFI` and to the
removable path `\EFI\BOOT\BOOTX64.EFI`, then made a firmware entry with
`efibootmgr`. Two faults:

- It made none when *any* entry's line said "Simurvan". An entry from an
  earlier install (another disk, a partition since removed) or one the
  user named so stopped this install's own: the firmware then tried the
  old entry and fell through to whatever came next, often the other system.
- Any `efibootmgr` error ended the install at its last step. Firmware
  with a full variable store (common after years of entries, and on some
  laptops with little NVRAM) refuses the write, though the removable path
  would boot. Firmware that accepts the write and keeps nothing went
  unnoticed.

## Decision

1. **An entry is Simurvan's by what it starts, and this install's by the
   partition it names**: the loader path, and the GPT partition GUID of
   its hard drive node, read from efivarfs (the parser doctor uses). The
   label proves nothing.
2. **Only Simurvan's own stale entries are removed**: those on a partition
   GUID the machine no longer has, and this install's own when `BootOrder`
   leaves it out (written again, first). Another system's entries, and
   Simurvan's on a partition that still exists (another disk's install),
   are never touched. When the partitions cannot be listed, nothing is
   removed.
3. **Written, then read back.** The entry counts only when efivarfs holds
   it on this install's partition and `BootOrder` lists it. Otherwise it is
   refused, with the reason (efibootmgr's error, or "accepted but not
   kept").
4. **A refusal on a disk of its own is a note**: the disk's removable path
   is Simurvan's, so the firmware still starts it; doctor already warns
   that only the fallback path is registered. **Beside another system it
   stops the install** with the steps to add the entry in the firmware's
   setup, since the firmware may pick the other system's EFI partition.

## Test

- Unit (`firmware.rs`): an entry already there writes nothing; a label
  alone, an entry on a removed partition (removed) and another disk's
  (kept); written and read back; out of `BootOrder` (written again); an
  efibootmgr error and a silent firmware (refused); partitions not listed
  (nothing removed). Installer: a refusal is a note on a whole disk and a
  stop beside another system.
- Dual-boot ISO E2E: before the install, a decoy entry labelled
  "Simurvan" that starts Simurvan's path on the other system's EFI partition. After
  it, exactly one entry starts Simurvan from its own EFI partition, first
  in `BootOrder`; the decoy is kept; both boots come up through it.
- Not proved in a VM: a full variable store (unit tests only).
