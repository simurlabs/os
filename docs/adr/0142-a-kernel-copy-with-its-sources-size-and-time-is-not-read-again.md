# 0142. A kernel copy that kept its source's size and time is not read again

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Builds on: [0008](0008-rollback-by-subvolume-swap.md) (the copy of `/boot`'s kernel files inside `@`, taken by a pacman hook after every transaction) and [0010](0010-fallback-boot-entry.md) (writing FAT safely). Edits neither.
- Audit SY-23 (info).

## Context

The pacman hook runs `simurvan boot backup` after every transaction that
touches firmware, mkinitcpio or systemd, and most of them leave the kernel
as it was. To see that, `boot::same_files` read every kernel, initramfs and
microcode file on the EFI partition and its copy byte for byte: hundreds
of MB on every such transaction, slow on eMMC and USB disks. Limine's
`fill_slot` also hashed a slot's old file even when its size already
differed from the new one.

## Decision

1. **The copy keeps its source's time**, when that time was more than 2 s
   (FAT's grain) before the copy began. A copy of a file written within
   the grain keeps its own time.
2. **Same size and same time, given on purpose, is the same file.** A
   later write to the source cannot carry the time the copy kept: it is at
   least the grain later, because the time was already that far in the
   past when the copy began. The copy shows the time was given, not its
   own, by its inode's change time (ctime), at least the grain after it: a
   copy that kept its own time can share the source's by chance, as the
   kernel stamps files from a clock that moves in ticks, and is never
   trusted this way. Only then is nothing read; otherwise both are read byte for byte
   as before, and a copy found the same is given the source's time (on the
   same condition), so the next transaction need not read it. This is how
   git treats a "racily clean" file in its index.
3. **Limine's slot** reads its old file only when the size matches.
4. Not taken from the audit: cached hashes in the slot manifest (a format
   change every installed machine would have to migrate), and the read-back
   check after a slot is filled, which is the proof the write happened.

## Consequences

- A transaction that does not touch the kernel reads none of `/boot`'s
  kernel files once each copy has its source's time.
- What the trust rests on: a file is never rewritten with an earlier time
  stamp equal to its old one. Restoring a different file with `touch -r`
  or a clock stepped back onto the exact stamp would defeat it; the next
  kernel update writes the copy again either way.
