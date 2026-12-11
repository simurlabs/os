# 0088. Step 7 writes the block image, makes it the machine's own and grows it

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Builds on: [0087](0087-the-new-system-is-one-block-image.md) (the image; this is its part S1b), S1b of [0086](0086-install-in-seconds-measured-plan.md), [0027](0027-image-install-rescue-and-verified-boot.md) decision 3 and [0039](0039-faster-install-measured-per-step.md) (the file-copy path, kept as the fallback), [0037](0037-fast-pull-request-builds-release-compression.md) (the fast ISO's 2900 MiB)
- Does not edit 0087 in place: where it differs from 0087's text (decision 3's `btrfstune -m`, decision 5 for the fast ISO), this ADR says so and decides.

## Context

ADR 0086's baseline (ISO E2E run 48676311969, a 2-vCPU VM on AMD EPYC
7763, not real hardware) spends 38.7 s of 70.4 s in step 7, *Install the
base system*: unpacking `root.tar.zst` and copying 10216 files from the
live root, all compressed again by btrfs as they are written. ADR 0087
(S1a) builds the same root as one btrfs image on every ISO build, but
leaves it off the medium and changes no install.

Found while doing this part: in the S1a pull request's ISO build (run
48739917805, job "Build the ISO") the block image was never built.
`iso/make-image.sh` removed the built root before the block image's
section, and `raw=$(( $(du …) - $(du …) ))` then failed as an arithmetic
error, which bash takes as the end of the whole `if` block without
`set -e` stopping the script. The build went on and passed; no image size
was ever printed. This ADR's pull request fixes it (decision 6).

## Decision

1. **Where the file system comes from.** When the medium carries the
   block image (`simurvan/image/root.btrfs` beside the archives) step 4
   (*Make the file systems*) makes the ESP and opens LUKS as before but
   makes no btrfs, and step 5 (*Btrfs subvolumes*) creates none: the
   image brings both. Step 7 writes the image to the root partition, or
   to `/dev/mapper/simurvan` when encrypted, as one sequential stream:
   16 MiB writes (`block_image::CHUNK`), a reader thread filling the next
   buffer while the last one is written, one `fsync` of the device at the
   end and none before. Nothing is decompressed or compressed again.
   Buffered large writes rather than `O_DIRECT`: the crates forbid
   `unsafe`, `O_DIRECT` wants aligned buffers, and with one sync at the
   end the kernel already writes the stream in large requests; which of
   the two is faster on real disks is for a measurement, not this ADR.
   The step names stay as they are, so ADR 0086's timeline measures step
   7 the same way; the check and the write are two lines of its own in
   the installer's log (`$ simurvan-installer: sha256 …`, `… write …`),
   so `install-timeline.tsv` shows how the step's time divides.
2. **Every machine its own file system UUID: `btrfstune -M`, not `-U`.**
   After the copy and before the mount, `btrfstune -M NEW DEVICE` gives
   the copy a new random file system UUID (version 4, from the kernel's
   random numbers). `-M` (like 0087's `-m`) changes the superblock only
   and keeps the image's UUID in the metadata as `metadata_uuid` (the
   `METADATA_UUID` incompatible feature, Linux 5.0 and later; the kernel
   reads the new UUID at once); `-U`/`-u` rewrite every metadata block of
   the file system, a time that grows with the image. `-M` rather than
   0087's `-m`: the same change, but the installer chooses the UUID, so it
   checks it afterwards instead of reading back whatever came: in the
   superblock (the new UUID as the file system UUID, the image's as its
   metadata UUID), and in udev's database after `udevadm trigger
   --settle --action=change`, which genfstab reads for fstab. libblkid's
   cache (`/run/blkid/blkid.tab`) is dropped so step 11's `blkid` (the
   kernel line's `root=UUID=`) reads the device again. Nothing reads a
   btrfs at boot before the kernel: Limine loads the kernel from the ESP.
3. **Checked before a byte is written.** The image is read whole and its
   SHA-256 held to the medium's signed manifest (ADR 0025), which covers
   it like every file of the tree, before the write begins; it must also
   be a btrfs labelled `simurvan` with 4 KiB sectors, a whole number of
   sectors long, its UUID never changed, and no larger than the partition
   (`block_image::plan`). This reads the image twice (check, then write);
   hashing during the write and checking before the copy is used would
   save one read, and is left for a measured follow-up.
4. **Fallback, never a stop.** Anything that keeps the image from being
   used — not on the medium, not in the manifest, not as built, too large,
   a failed write, `btrfstune`, the UUID check, udev keeping the old UUID,
   the mount or the resize — makes step 7 say why in a note, unmount
   what was mounted, make the file system over whatever was written
   (`mkfs.btrfs`, the subvolumes) and copy the files from the archives as
   before (ADR 0027, ADR 0039). A medium that disappears between step 4
   and step 6 makes the file system in step 6 (*Get the base system*), as
   without the image. `root.tar.zst` and `shared.list` stay on the medium
   for this until S1d.
5. **ADR 0087 decision 4 (subvolume UUIDs): kept for now.** Every machine
   installed from one ISO gets its own file system UUID, but its
   subvolumes (`@`, `@home`, ...) keep the image's subvolume UUIDs, and
   the device keeps the image's device UUID. Inside one machine this is
   harmless: nothing names a subvolume by UUID there (fstab and the
   kernel line mount by name, snapper's snapshots get UUIDs of their
   own). It matters only to `btrfs send`/`receive` into one backup target
   from two machines installed from the same ISO, where `receive` could
   take one machine's `@` as the other's parent. btrfs-progs has no tool
   that changes a subvolume's UUID in place; the way out is a snapshot
   of each subvolume at install, which costs a metadata copy per
   subvolume. Decided when Simurvan offers send/receive backups, with a
   test; until then this is a known limitation, written here.
6. **How the image reaches the medium in this part.** A fast ISO build
   carries the block image when the ISO stays under its 2900 MiB limit
   with it (ADR 0037, the medium test's 3 GiB stick):
   `root_image_carry` adds the tree as it stands, the ESP image xorriso
   appends and a 64 MiB margin to the image's size; under the limit it
   goes on as `simurvan/image/root.btrfs`, otherwise it stays off and the
   build log says by how much. A release ISO does not carry it (0087
   decision 5, S1c). The build's own size check (`iso_size_check`) stays
   the last word. `make-image.sh` keeps the built root until the block
   image has taken it, and measures it with each `du` checked on its own.
   An estimate, not a measurement: the S1a run's fast ISO was 2126 MiB
   without the image, and 0087 estimates the image at 1.6 to 1.9 GiB, so
   with today's archives on the medium the fast ISO may not fit and step 7
   would still copy files; the first ISO build of this pull request
   prints the image's real size and the verdict. If it does not fit, S1c's
   choice (0087 decision 5: drop the archives once releases are hosted
   beyond 2 GiB, or one image for both the live system and the install)
   is what makes room, decided with Saman on that number.

## What CI measures

The ISO E2E install job prints, beside its per-step table, which way step
7 went (`NOTE step 7 (ADR 0088): …`) with the image's size, the time of
the write, the new UUID and the size it grew to, or why the files were
copied. The installed system's test checks, either way, that the root
file system fills its partition and that fstab names its UUID. The
expected saving (most of step 7's 36 s of file work, down to reading and
writing the image at the VM disk's speed) is an estimate until that job
measures it, in a VM, said beside its number. No install time is claimed
here.

## Tests

- Rust (`block_image`): the superblock read as mkfs.btrfs 7.3 writes it
  (offsets checked against `btrfs inspect-internal dump-super`), the
  planner's refusals, the writes in order in whole sectors, the check
  against the manifest, the copy byte for byte without truncating the
  device, `btrfstune -M` before the mount and the resize after it, the
  copy's own UUID checked.
- Rust (`steps`): an install from a medium with the block image runs no
  `mkfs.btrfs` and creates no subvolume, tunes before it mounts, grows
  after, puts `/boot` on the ESP; a changed or unlisted image is never
  written and the files are copied; a failed `btrfstune` or a stale udev
  UUID falls back; without the image nothing changes.
- `tests/adr_0088_test.sh`: the ADR; `root_image_carry`; the S1a
  regression; with btrfs-progs, a real image written by
  `simurvan-installer --block-image-write` and tuned with the commands
  `--block-image-after` prints; as root with a loop device, mounted and
  grown to the device (skipped, and said, in an unprivileged container).

## Consequences

The installed system's root btrfs carries the `METADATA_UUID` feature
when it came from the block image; `btrfs check`, the kernel and
btrfs-progs read it, and nothing Simurvan boots with reads btrfs before
the kernel. The ISO build takes longer by a second `mkfs.btrfs` in a fast
build (0087) and by a copy of the image onto the tree when it is carried;
the medium check at boot reads it as it reads every file.
