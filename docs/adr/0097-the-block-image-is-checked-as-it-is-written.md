# 0097. The block image is checked as it is written, in one read

- Status: proposed (2026-12-12)
- Date: 2026-12-12
- Audit fix IC-3 (medium). Builds on [0088](0088-step-7-writes-the-block-image.md) (step 7 writes the block image; its decision 4, the fallback, is kept), [0025](0025-trusted-medium-and-hardware-report.md) (the medium's signed manifest), [0086](0086-install-in-seconds-measured-plan.md) S2 (one stream, one sync).
- Does not edit 0088 in place. It replaces 0088 decision 3's order ("checked before a byte is written": the image read whole and hashed, then read again and copied), which 0088 itself left "for a measured follow-up".

## Context

Step 7 read `root.btrfs` whole to hash it against the manifest
(`block_image::verify`), then opened it again and copied it to the root
partition (`block_image::write`) without hashing. The bytes that reached
the disk were never the ones checked: a marginal USB stick, a USB reset in
the middle of the copy, or a medium swapped after the check (when the ISO
is not copied to RAM) gives a second read that differs from the first, and
that copy was kept unverified. Btrfs's metadata checksums catch some of it
later; a data block whose checksum happens to match its corrupt content is
not caught, and a bad one shows up only as EIO on the installed system.
The two reads also doubled step 7's medium I/O (2 to 3 GB from what is
usually USB flash).

## Decision

1. **One read, hashed as it is written.** `block_image::write` feeds each
   chunk to SHA-256 as it hands that same buffer to the device. After the
   one `fsync` it compares the digest with the manifest's. The separate
   `verify` pass is gone.
2. **Nothing unverified is kept.** On a digest that differs, or on any
   failure once writing began (a short read, a write error), the bytes
   written are zeroed again and synced (best effort), and the write fails
   with the reason. The install falls back to the file copy (0088
   decision 4) exactly as it did when the check failed before the write;
   the file copy's own `mkfs` makes the partition anew. What a changed
   image leaves on the partition is exactly this: every byte up to the
   image's size is zero again, nothing past the image's size is touched,
   and no btrfs superblock is left (at 64 KiB) for `btrfstune` or a mount
   to find. An image the manifest does not cover is still never written
   at all.
3. **The check still comes before the copy is used.** Nothing reads,
   tunes (`btrfstune -M`) or mounts the copy until the write returned and
   its digest matched. `simurvan-installer --block-image-write` is the
   same writer, so `tests/adr_0088_test.sh` holds as before: a changed
   image is refused and the device it was written to keeps none of it
   (written, then zeroed, as decision 2 says; the test's device starts
   zeroed, so its check that nothing of the image is there is unchanged).
4. The plan's other checks stay before the write: the image is a btrfs
   labelled `simurvan` with 4 KiB sectors, a whole number of sectors, its
   UUID never changed, no larger than the partition (`block_image::plan`).

## Consequences

- The tests change with this, and say so: where a changed image used to
  leave the partition untouched ("nothing written to the partition"), the
  install's and `block_image`'s tests now hold decision 2's state instead
  (the image's span zero, the bytes past it as they were, no btrfs
  superblock). An image the manifest does not cover still leaves the
  partition untouched, and its test is unchanged.
- Step 7 logs one detail line for the block image,
  `$ simurvan-installer: write … one sync), sha256 of what is written
  against the medium's manifest`, where it logged two (`sha256 …`, then
  `write …`, ADR 0088). The E2E timeline (`tests/e2e/live-lib.sh`, ADR
  0039) shows the check and the write as one stretch of step 7.

- Step 7 reads the image once. The saving is an estimate until an ISO E2E
  run measures it; no install time is claimed here.
- An image that is not as built now costs one write and one zeroing pass
  before the fallback, where before it cost one read. That is the rare
  case (a damaged medium); the common case loses a whole read.
- The digest covers what this process handed to the kernel, not a read
  back from the device: a device that loses a write it acknowledged is
  outside it, as it was before.
- `root.tar.zst` (the file-copy path) is still hashed in one read and
  unpacked from a second (`image::open`, then `zstd | tar`); the same
  pattern applies there at lower stakes and is left for its own change.
