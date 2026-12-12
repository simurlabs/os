# 0010. Boot the kernel from before the update while an update runs

- Status: accepted; to be superseded by [0021](0021-limine-bootloader.md) (Limine) when ROADMAP phase 1A is done; the fallback entry is `simurvan-fallback-<hash>.conf` (named by its contents), not the `simurvan-fallback.conf` the consequences name (audit SY-21)
- Date: 2026-11-28

## Context
ADR 0009's recovery is a service: it only helps a machine that boots. A
power cut while pacman replaces the kernel or the initramfs can leave
`/boot` (FAT, outside every snapshot) without a working pair, and then the
normal systemd-boot entry starts nothing.

## Decision
After the pre snapshot and before pacman, `simurvan update` copies the files
the normal entry boots (kernel, microcode, initramfs) to
`/boot/simurvan-fallback/`, writes the entry `simurvan-fallback-<hash>.conf`
with the normal entry's options, and makes it the default with
`bootctl set-default` (the `LoaderEntryDefault` EFI variable).

The EFI partition is FAT, with no journal. The first version renamed new
copies over old ones; the x86_64 ISO test then cut the power during an
update, and the firmware refused the fallback initramfs ("Error preparing
initrd: Volume corrupt"): the directory entry on disk still pointed at the
old file's clusters, which the synced FAT table already listed as free.
So nothing the fallback needs is ever overwritten: each file gets a name
from its contents (`<hash>-<name>`), is synced with its directory, and an
identical file is reused, never rewritten; the entry is written under a new
name the same way, then made the default, and only after that are older
copies and entries deleted (entries first, so no entry points at a deleted
file). Every copy elsewhere also syncs its directory after the rename.

A second power-cut run then found the copies present but empty (0 bytes):
on FAT a rename writes the new directory entry with size 0 and no first
cluster, and the real values only reach it when the file's inode is
written. So after every rename the file is synced under its new name,
then its directory (`settle_rename`). When the update ends, verified or
undone, `bootctl set-default ""` makes the normal entry the default again.
If the undo fails, the fallback stays the default.

Cut off half way, the next boot starts the pre-update kernel; its modules
are exactly the ones the undo puts back, so the recovery service runs on a
consistent system, undoes the update and takes the fallback off. If the
update had been verified but the fallback was not taken off yet, recovery
takes it off and reboots into the new kernel (`--reboot-if-needed`).

If the fallback cannot be set up, the update does not start. Machines with
no systemd-boot entry (a VM booted with `-kernel`) have nothing to fall
back to and skip it. Copies are skipped when identical.

## Consequences
- An update can no longer leave the machine unable to boot through
  `/boot`: proven by tests/e2e/iso-x86_64.sh, which deletes the initramfs
  in the middle of pacman, cuts the power, and checks that the next boot
  came up from `simurvan-fallback.conf` and recovered.
- About one more kernel and initramfs on the EFI partition (1 GiB).
- The fallback entry stays in the menu between updates: the kernel from
  the start of the last update, bootable by hand.
