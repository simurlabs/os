# 0087. The new system is one block image, built the same every time

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Builds on: [0086](0086-install-in-seconds-measured-plan.md) (S1 of the plan), [0027](0027-image-install-rescue-and-verified-boot.md) decision 3 (the system image on the ISO), [0039](0039-faster-install-measured-per-step.md), [0051](0051-install-under-90-s.md), [0037](0037-fast-pull-request-builds-release-compression.md) (compression profiles)

## Context

ADR 0086's baseline (ISO E2E run 48676311969, a 2-vCPU VM on AMD EPYC
7763, not real hardware) spends 38.7 s in step 7, *Install the base
system*. Its timeline (`install-timeline.tsv`) puts 36 s of it in one
stretch, `(files: archive)`: `zstd -dc | tar -x` of `root.tar.zst` (606 MiB
on the medium) file by file, beside it 10216 files (1467 MiB) copied one
by one from the live root's xz squashfs and hashed (SHA-256), and all of
it compressed again by btrfs (zstd:1) as it is written. The install does
the build's work a second time, on the slowest processor it will ever
meet. Step 10's 23 s are `mkinitcpio -P` (S2, not here).

The archive plus `shared.list` exist to keep the ISO under GitHub's 2 GiB
limit for one release file (0027, 0045): the release ISO is 1943 MiB, 104
MiB under it, in that same run.

## Decision

1. **The image.** The ISO build writes the new system's root file system
   as one btrfs image: `iso/make-image.sh` lays the built root out as the
   install mounts it (`crate::plan::SUBVOLUMES`: `@` the root, `@home`,
   `@snapshots`, `@log`, `@pkg`; each mount point an empty directory in
   `@`; `/boot` empty, it is the ESP's), by renames only, and
   `mkfs.btrfs --rootdir --shrink` writes it with its data compressed by
   btrfs itself (zstd 15 for release, 3 for fast; the level only changes
   the writer's effort), label `simurvan` (`root_image::FS_LABEL`, the one
   step 4 gives today), no default subvolume (the install mounts each by
   name). `simurvan-installer --root-image-mkfs` decides the whole call;
   `iso/root-image.sh` runs it and checks the result (`btrfs check`, the
   label, one subvolume each).
2. **The same every time.** From the same tree the image is the same
   file, byte for byte:
   - its time is the newest `%BUILDDATE%` of its packages, never the clock,
     given as `SOURCE_DATE_EPOCH` (btrfs-progs 7.3): no package file is
     newer, so each keeps its own time (`pacman -Qkk` reads it); what the
     build made itself takes this one;
   - its file system and device UUIDs are derived (SHA-256 of the package
     set and the time, RFC 9562 version 8): another package set is another
     UUID;
   - `DETERMINISTIC_SEED=1` derives btrfs's other UUIDs from them and
     walks the tree sorted (btrfs-progs 7.3);
   - what 7.3 still takes from the clock and libuuid, the subvolumes that
     `--subvol` makes, comes from `iso/reproducible/mkfs-seed.c`,
     preloaded into mkfs.btrfs alone; without its seed or its time it
     stops mkfs.btrfs rather than let the image be half reproducible.
   A fast build writes the image twice and stops if the two differ;
   `tests/root_image_test.sh` writes it from two trees made in opposite
   orders a second apart and holds them to one SHA-256, reads one back
   whole (`btrfs restore`), and fails without the seed or the sorted walk
   (both mutations checked). Not yet claimed: two independent builds
   giving the same image. The tree itself still carries values of its
   build (pacman's `%INSTALLDATE%`, its log, generated caches); making the
   tree the same is S4's, and with it this image follows.
3. **The install writes it (S1 part 2).** After partitioning (and opening
   LUKS), step 7 writes the image to the root partition, or its mapped
   device, as one sequential stream in large blocks with progress, gives
   the copy its own file system UUID (`btrfstune -m`: the superblock only),
   mounts the subvolumes as today and grows the file system to the
   partition (`btrfs filesystem resize max`). Nothing is decompressed or
   compressed on the machine: the data stays as the build compressed it.
   Then what is the machine's own, as today: fstab (`genfstab -U`), host
   name, user, machine id, pacman keyring, the hardware plan's packages
   from the driver cache (0042, 0043, 0045), Limine's entries, encryption.
   One sync at the end, no per-file fsync (0086 S2). A streaming copy in
   the installer, not `systemd-repart` `CopyBlocks=`: the installer
   already partitions (beside another system too, 0069), and CopyBlocks is the
   same sequential copy behind a second partitioner.
4. **Every machine's own UUIDs.** Every copy gets its own file system
   UUID; the subvolumes' UUIDs are the image's on every machine installed
   from one ISO. Harmless inside one machine; part 2 decides whether a
   backup target receiving from two such machines needs them changed.
5. **Size decides how it reaches the medium.** The image is the whole
   root, so it cannot share files with the live root as the archive does.
   Its size is measured by every ISO build (`make-image.sh` prints it, with
   the uncompressed size, the time it took and its SHA-256). Estimated, not
   measured: 1.6 to 1.9 GiB, which with today's live root does not fit
   under 2 GiB. Two ways, chosen with Saman on the measured number: (a)
   releases hosted beyond GitHub's 2 GiB file limit (Saman, 2026-12-04:
   SourceForge and a torrent, checksums signed on GitHub; not yet an ADR),
   the archive and `shared.list` dropped; (b) one image for both: the live
   system boots read-only from the same btrfs image with its live-only
   files over it, so the medium carries the root once.

## Parts

- **S1a (this ADR, first pull request):** the image built, checked and
  measured on every ISO build, the same twice; not on the medium.
- **S1b:** step 7 writes the image (decision 3), test first against the
  installer's command script; the ISO E2E measures it in a fast build
  that carries the image (the fast ISO's limit is 2900 MiB, 0037).
- **S1c:** the release medium carries it (decision 5).
- **S1d:** the archive, `shared.list` and their copy code removed once
  S1b and S1c hold.

## Consequences

The ISO build needs btrfs-progs 7.3 or later and a C compiler (both in
the snapshot of 2026/11/29). It takes longer by the time mkfs.btrfs
takes, printed in its log. No install time changes with this part: the
expected saving (most of step 7's 36 s, down to the time to write the
image at the disk's speed) is an estimate until S1b's ISO E2E measures
it, in a VM, said beside its number.
