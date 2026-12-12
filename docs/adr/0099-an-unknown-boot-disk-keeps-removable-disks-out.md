# 0099. When the ISO's own disk is unknown, no removable disk is offered

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix IC-8 (low). Builds on [0022](0022-native-installer.md) (the disks the installer offers: never the one the ISO runs from), [0025](0025-trusted-medium-and-hardware-report.md) (finding the medium after `copytoram`).
- Decided by Saman, 2026-12-12: "ISO running (/run/archiso) and boot disk unknown -> refuse all removable disks with a clear message".

## Context

`disks::boot_disk` finds the disk the live ISO started from: the parent of
what is mounted at `/run/archiso/bootmnt`, or after `copytoram` (which
unmounts it) the device the kernel command line names, or for an ISO kept
as a file the disk holding that file. Each step gives up silently
(`.ok()?`) when a helper fails, and the result is `None`. With the stick
unmounted, the "mounted" refusal does not catch it either, so the stick
the ISO runs from was offered as a target with nothing said. Erasing it
leaves the live system running from RAM, but the install then reads its
image and block image from the disk it just erased: it falls back, or
fails ("the medium is no longer there: downloading").

## Decision

1. While the live ISO runs (`/run/archiso` exists) and its disk could not
   be found, every removable disk (lsblk `RM`) is refused, each with the
   reason: the disk the Simurvan ISO started from could not be found and
   may be this one; start the ISO again without copying it to memory, or
   install to a disk that is not removable.
2. A removable disk refused for another reason (mounted, read-only, too
   small) keeps that reason. Fixed disks are offered as before.
3. When the boot disk is known, only it is refused, as before. Outside the
   ISO (no `/run/archiso`) nothing changes.

## Consequences

- On a machine where the helpers fail, installing to a USB disk is not
  possible until the ISO is started so that its disk can be found. That
  is the safe side: the other side erases the medium mid-install.
- A USB disk that reports itself as fixed (some USB SSD enclosures clear
  `RM`) is not covered by this rule; it is not covered by "removable" in
  the decision either.
