# 0054. A finished install is never free space: the partitions say whether the install finished

- Status: proposed (2026-12-06); bug fix found by the 2026-12-06 code audit (IC-01, IH-02)
- Date: 2026-12-06
- Amends: [0023](0023-dual-boot-free-space-and-boot-look.md) (decision 8: how a re-run finds an unfinished free-space install)

## Context

ADR 0023 decision 8 lets a re-run reuse the two partitions a failed
free-space install left behind, "found by their partition names, `Simurvan
EFI` and `Simurvan`, inside the same gap". `disks::parse_table` built that:
any GPT partition with one of those names counted as free space.

Every install writes those names, finished or not, whole-disk installs
included. So booting the ISO on a machine with a working Simurvan, beside
another system or alone, made *Next to what is there* the first and selected
choice, with "every other partition is kept" on the screen, and step 1
deleted the working system and its `/home` (`sgdisk -d`). Nothing checked
that the install had ever finished. ADR 0023 decision 1, "no change to an
existing partition", was broken by the very rule meant to serve it.

A second fault sat in the same path: after step 2 the new partitions were
found in `lsblk -l` output split on single spaces. `lsblk -l` pads its
columns, so on a disk with ten or more partitions the type column read
empty and the install stopped after the table was already written.

What can tell a finished install from an unfinished one without mounting
or unlocking anything: the partition table itself, which the installer
writes and which the disk scan reads already (`sfdisk --json`).

## Decision

1. **Two names, one for each state.** The installer makes its two
   partitions as `Simurvan EFI (unfinished)` and `Simurvan (unfinished)`
   (step 2, whole disk and free space alike). The finished names, `Simurvan
   EFI` and `Simurvan`, are written by the install's very last disk write,
   after `/var/lib/simurvan/installed` and the factory snapshot are synced
   (step 11). sgdisk writes both GPT headers in that one call; udev reads
   the two partitions again so `lsblk` and `/dev/disk/by-partlabel` show the
   finished names at once.
2. **Only the unfinished names are reclaimed.** `parse_table` counts a GPT
   partition as free only when its name is exactly one of the two
   unfinished names. A finished install's partitions are in use like
   another system's; *Look again* lists them as kept. Every install made before
   this ADR carries the finished names, so it is kept too.
3. **A power cut at any point gives one honest state.** Before the rename:
   an unfinished install, reclaimed and done again by the next run. After
   it: a finished install, kept. A failed step (the firmware refusing a
   boot entry, a failed check) leaves the unfinished names, and the stopped
   screen already says Simurvan is not complete.
4. **The new partitions are found by number and name.** After step 2 the
   install reads `lsblk -P` (`KEY="value"` pairs, nothing to misalign) and
   takes partition numbers `esp` and `root` of the plan, each required to
   carry its unfinished name; otherwise it stops before formatting.

## Consequences

- Booting the ISO on a machine with Simurvan can no longer delete it
  through *Next to what is there*. Reinstalling over a finished Simurvan is
  the whole-disk choice, which already names every partition it erases.
- A disk with a finished Simurvan and too little other free space is not
  offered *Next to what is there* (it says how much free space it found).
- Rescue (ADR 0027 decision 7) looks for the finished names, so it finds
  only installs that finished, which are the ones it can repair.
- Tools that look for `PARTLABEL=Simurvan` (rescue, the E2E scripts) see it
  only on finished installs.

## Rollback

Reverting the code brings back the old rule; partitions renamed by this
version keep the finished names, which the old rule also read, so nothing
installed needs changing. An unfinished install left by this version keeps
its unfinished names and would not be reclaimed by the old rule; the
whole-disk choice still erases it.
