# 0090. The block image is written single, compressed harder for fast builds, and measured against what it should be

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Builds on: S1e of [0086](0086-install-in-seconds-measured-plan.md), [0087](0087-the-new-system-is-one-block-image.md) (the image, its reproducibility), [0088](0088-step-7-writes-the-block-image.md) (step 7 writes it; the carry rule), [0089](0089-the-live-system-boots-from-the-system-image.md) (the live root stands on it; decision 6 asked for "the image without its empty chunks"), [0037](0037-fast-pull-request-builds-release-compression.md) (fast and release compression, the fast ISO's 2900 MiB)
- Does not edit 0087, 0088 or 0089 in place. Where it differs from them (0087's zstd 3 for fast builds, 0088's `after_mount` list), this ADR decides.

## Context

The ISO build of ADR 0089's pull request (#191, run 48767192245, job
"Build the ISO", head a6dc4eb, fast compression) printed:

| | MiB |
|---|---|
| the files of the image's root | 3732 |
| the block image `root.btrfs` | 3229 |
| of it used by btrfs (`bytes_used`) | 2006 |
| the live root `airootfs.sfs` | 1203 |
| `root.tar.zst` | 713 |
| the fast ISO with the image, without the layer | about 4215 |

so the image stayed off the medium. 1223 MiB of the 3229 are allocated
chunks btrfs does not use.

### Why: three causes, found in btrfs-progs 7.3 and measured

Measured here with btrfs-progs 7.3 (`mkfs.btrfs --rootdir --compress
--shrink`, the five subvolumes as the build lays them out) on a stand-in
root: 1949 MiB of files, 49 987 inodes (binaries, libraries, text; an
aarch64 `/usr`, not Simurvan's root, which compresses less: 2006 of 3732
MiB used against 808 of 1949 here). Times on 2 vCPUs, one mkfs at a time
unless marked.

| flags | image | used | data chunks (used) | metadata chunks (used) | mkfs |
|---|---|---|---|---|---|
| zstd 3, metadata DUP (0087, fast) | 1629 | 808 | 1088 (758) | 512: one 256 MiB DUP chunk (48) | 16 s |
| no compression, metadata DUP | 3341 | about 2028 | 2800 (1956) | 512 (72) | — |
| zstd 3, single | 1173 | 807 | 1088 (756) | 80 (47) | 15 s |
| zstd 6, single | 1117 | 770 | 1040 (717) | 72 (45) | 28 s (beside another) |
| zstd 9, single | 1109 | 764 | 1032 (713) | 72 (46) | 45 s |
| zstd 15, single (0087, release) | 1045 | 722 | 968 (671) | 72 (42) | 187 s (beside another, part of it) |

1. **Compression is applied, and not the problem.** btrfs uses 41 % of
   the files' size here (2006 of 3732 MiB, 54 %, in CI, where firmware and
   modules are already zstd files and images and fonts do not compress);
   without `--compress` it uses 104 %. btrfs compresses each 128 KiB
   extent on its own (`BTRFS_MAX_COMPRESSED`), so it never reaches a
   stream compressor's ratio (`root.tar.zst`, `mksquashfs`). Level 15
   stores 11 % less data than level 3 for twelve times the time; level 6
   5 % less for about twice.
2. **Metadata is DUP in 256 MiB chunks.** mkfs.btrfs's default for one
   device is metadata (and system) `DUP`; for a file system under 50 GiB
   its metadata chunks are 256 MiB (`init_alloc_chunk_ctl_policy_regular`
   in `kernel-shared/volumes.c`), two copies each: 512 MiB for 48 MiB of
   metadata here, 0.5 to 1 GiB in CI. `single` metadata comes in 8 MiB
   chunks.
3. **mkfs.btrfs keeps every block group type at most 70 % full while it
   fills, and `--shrink` keeps the empty chunks.** `btrfs_try_chunk_alloc`
   (`kernel-shared/extent-tree.c`) allocates a new chunk once used plus
   reserved reaches 70 % of what is allocated, so a finished image has up
   to 10/7 of its data in data chunks (1088 for 756 MiB above, the same
   with or without compression); `btrfs_mkfs_shrink_fs`
   (`mkfs/rootdir.c`) only cuts the device after its last chunk, and the
   empty chunks lie between used ones. They are never written: the image
   file has holes there (the 1629 MiB image above has 860 MiB written),
   but an ISO 9660 medium stores them as zeros, and step 7 writes them.
   mkfs.btrfs has no option for this. Writing to a loop device of a
   chosen size (no `--shrink` growth past it) packs a little tighter
   (1050 MiB for the 1173 above) but fails when the device fills before
   the metadata is written (1000 MiB: mkfs.btrfs aborts), so it would need
   a search over sizes; not done here.

Not the cause: per-subvolume preallocation (chunks belong to the file
system, not to a subvolume; the four subvolumes beside `@` are nearly
empty), the package cache (`image_prune` empties `/var/cache/pacman/pkg`
before staging, ADR 0087), the node size (16 KiB, the kernel's default,
kept: a different node size is the installed file system's for good).
What the root holds (gcc, LLVM, documentation, locales, static libraries)
is the package set's, the same files `root.tar.zst` installs; leaving
files out of the image would make it a different system from the file-copy
install's, so nothing is left out here.

## Decision

1. **The image is written `single`.** `--metadata single --data single`
   (`root_image::PROFILE`, part of `--root-image-mkfs`), so its system
   chunks are single too. The image is read once, by the install (and by
   the live system, read-only): a second copy of its metadata on the
   medium protects nothing the medium's signed manifest does not.
2. **The installed system's metadata is DUP again.** Step 7, after
   `btrfs filesystem resize max`, runs `btrfs balance start
   -mconvert=dup,soft MOUNT` (`block_image::after_write`): metadata and
   system chunks become DUP, as step 4's own `mkfs.btrfs -f -L simurvan`
   makes them; data stays single as it was; `soft` leaves any chunk that
   is DUP already. It rewrites only metadata (about 1 KiB a file, some
   100 to 200 MiB for this root by the measurement above, written twice);
   its time is part of step 7 and the ISO E2E measures it, in a VM, said
   beside its number. Its failure is step 7's: the install falls back to
   copying files (0088). The image's empty data chunks are free space on
   the disk like any other (the kernel normally deletes empty block groups
   of a mounted file system in the background; nothing here relies on it).
3. **Fast builds use zstd 6.** `root_image::level("fast")` is 6, the
   level its archives already use; release stays 15, btrfs's highest. Any
   level is read by any kernel with btrfs zstd (4.14 and later), and the
   decoder's speed does not depend on the level, so this is build time
   only (about twice level 3's).
4. **Measured on every build, and guarded.** `root_image_measure` reads
   the image's size, what btrfs uses, what of the file is written (its
   holes are the empty chunks) and what its data, metadata and system
   chunks take and how many are DUP; `make-image.sh` prints all of it, and
   the medium with the image with and without `root.tar.zst` and
   `shared.list`, beside both limits. `root_image_guard` stops the build
   on a regression: any DUP chunk; btrfs using more than 3/4 of the files'
   size (the data not compressed); an image over 3/2 of what btrfs uses
   plus 64 MiB once it uses 512 MiB (more empty chunks than mkfs.btrfs's
   70 % rule leaves); an image over 3 times the live root `airootfs.sfs`.
   Every value is checked a number before any arithmetic, and no divisor
   is zero, outside any `$(( ))` that could end the block (0088's fix).
5. **Unchanged.** The image's UUIDs, time and walk order (0087), so it is
   the same file twice; its label and subvolumes; `root.tar.zst`,
   `boot.tar.zst` and `shared.list` (S1d); the carry rule (0088, 0089).

## What that gives, and what it does not

Estimates from CI's figures and the factors measured above (data in 10/7
as many chunk bytes as it uses; metadata about 135 MiB, in 8 MiB chunks);
the build prints the real ones.

| | today (#191) | with this ADR (estimate) |
|---|---|---|
| fast image (zstd 6) | 3229 MiB | about 2.7 to 2.8 GiB, about 1.9 GiB used |
| release image (zstd 15) | about 2.9 GiB (not printed: release builds do not carry it) | about 2.6 GiB, about 1.8 GiB used |
| fast ISO with image and layer (layer about 400 MiB, 0089) | about 4600 MiB | about 4150 MiB |
| the same without `root.tar.zst`, `shared.list` (S1d) | about 3900 MiB | about 3450 MiB |
| limits | fast 2900 MiB; release 2048 − `ISO_MARGIN_MIB` = 1984 MiB | |

So this step takes roughly 450 MiB off the fast image (more off a release
one), and **still neither ISO carries it**: the empty chunks of cause 3
(about 0.8 GiB) remain the largest part of the gap. Were the image only
what btrfs uses (about 1.9 GiB), a fast ISO without the archives (S1d)
would come to about 2.6 GiB, under 2900 MiB; with them, about 3.3 GiB, over
it. A release ISO cannot carry this root at all under 1984 MiB: its data
alone, compressed by btrfs, is about 1.7 GiB. Each way to close the gap is
its own decision with Saman, on the figures the build now prints:

- **(a) Holes that cost nothing on the medium:** the image inside a
  container that keeps them (a squashfs, which stores runs of zeros as
  nothing and which the live initramfs already mounts), with the live
  initramfs and step 7 reading it there; step 7 could then also skip the
  empty chunks instead of writing zeros. Changes the medium's layout
  (0088, 0089).
- **(b) A packed image from mkfs.btrfs:** a loop device sized by search
  (a few mkfs runs, each one full image build), about 10 % here; or an
  mkfs.btrfs taught upstream to drop empty chunks and pack before it
  shrinks.
- **(c) S1d:** the archives off the medium when the image is on it.
- **(d) A smaller root** for a release ISO, or 0087 decision 5 way (a).

## What CI measures

The ISO build prints, beside the image's SHA-256: its size, what btrfs
uses, what is written, its chunks by type and DUP count, the two ratios,
and the medium with the image with and without the archives against both
limits; a regression stops it. The ISO E2E, when a medium carries the
image, takes step 7's block path, which now ends with the metadata made
DUP; its note says so. No install time is claimed here.

## Tests

- `tests/adr_0090_test.sh`: this ADR, indexed, in the changelog and
  docs/ISO.md, 0087 to 0089 not edited; the installer's mkfs.btrfs call
  (single, zstd 6 fast, 15 release, no DUP); `root_image_guard` on
  today's CI figures (refused), on good ones, at each limit, and on wrong
  input; with btrfs-progs 7.3 or later (the CI Arch job): an image built
  through `iso/root-image.sh` with the real flags is checked, the same
  twice, single throughout, its data really compressed (zstd extents in
  `@`, btrfs using a fraction of the files' size), release no larger than
  fast, and the guard passes it and refuses a DUP image and an
  uncompressed one; as root with a loop device and btrfs (the CI Rust
  job): a single image written, tuned and mounted as step 7 does, grown,
  and its metadata and system DUP after `after_write`'s commands, data
  still single, the file system whole; the wiring in `make-image.sh` and
  CI.
- Rust: the mkfs call's profile and levels (`root_image`), `after_write`'s
  balance after the resize, metadata only (`block_image`), step 7's order
  and note (`steps`).

## Consequences

The medium's image shrinks by about a seventh; the installed system has
the same profiles as before (metadata and system DUP, data single). Step 7
does one more thing, a metadata-only balance, whose cost the E2E shows.
Fast builds spend about twice as long writing the image (twice, for its
reproducibility check). The image still does not reach the medium; the
decision on (a) to (d) is next.
