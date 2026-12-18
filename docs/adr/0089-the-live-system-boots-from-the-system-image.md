# 0089. The live system boots from the system image: the medium carries the root once

- Status: proposed (2026-12-11)
- Date: 2026-12-11
- Builds on: S1c of [0086](0086-install-in-seconds-measured-plan.md), [0087](0087-the-new-system-is-one-block-image.md) decision 5 (b), chosen by Saman on 2026-12-11, [0088](0088-step-7-writes-the-block-image.md) (step 7 writes the image; the carry rule), [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (the live initramfs), [0025](0025-trusted-medium-and-hardware-report.md) (the medium check), [0045](0045-driver-cache-on-the-iso.md) (the release margin)
- Does not edit 0087 or 0088 in place. Where it differs from 0088 decision 6 (a release ISO never carries the image), this ADR decides.

## Context

ADR 0088 lets a fast ISO carry the block image only when it fits under
2900 MiB beside everything else. The ISO E2E of its pull request (run
48755938139, a 2-vCPU VM on the slowest CI class, not real hardware) still
copied files in step 7 (24.9 s; step 10 17.9 s). Its ISO build measured
for the first time what 0087 had estimated (fast compression):

| | MiB |
|---|---|
| the fast ISO without the block image | 2126 |
| its live root, `airootfs.sfs` (2265 MiB of files) | 1203 |
| `root.tar.zst` (the install's archive) | 713 |
| `boot.tar.zst` | 30 |
| the block image `root.btrfs` (3732 MiB of files) | 3229 |

The image is not 0087's estimated 1.6 to 1.9 GiB but 3229 MiB, beside a
live root of 1203 MiB that shares 1467 MiB of its files (0087). The release
ISO was 1943 MiB (0087's run 48676311969), 104 MiB under GitHub's 2 GiB
limit for one release file.

Saman chose 0087 decision 5's way (b) over moving releases beyond GitHub
(a): the live system boots from the same image, so the medium carries the
root once.

## Decision

1. **The live root stands on the image.** When the medium carries
   `simurvan/image/root.btrfs`, it also carries `arch/x86_64/airootfs.layer`
   (one line: `simurvan/image/root.btrfs @`), and `arch/x86_64/airootfs.sfs`
   is no longer the whole live root but the live system's own layer over
   the image. The live initramfs (`hooks/simurvan-medium`,
   `simurvan_live_mount_handler`) mounts, each from a read-only loop
   device: the layer (squashfs) at `/run/archiso/airootfs`, the image's
   root subvolume `@` (btrfs, `ro`) at `/run/simurvan/image-root`; the live
   root is an overlay of the layer over the image with archiso's tmpfs
   (`cowspace`, or `cow_device`) over both. It writes what the root stands
   on to `/run/simurvan/live-root`. The image is the same file step 7
   writes to the disk (ADR 0088), never written by the live system. Without
   the marker archiso's own handler mounts `airootfs.sfs` as the whole live
   root, exactly as before: a medium that does not carry the image (a
   release ISO today, see 5) boots unchanged.
2. **The layer is exact.** `iso/live-layer.py` compares the live root
   mkarchiso built with the image's `@` as it is staged: a file of the
   live root leaves the layer only when the image has it at the same path
   with the same type, bytes, mode, owner, extended attributes and link
   target (only its time may differ: nothing in the live system reads it);
   a file with more than one name only when every name does; every
   directory stays (its mode and owner, merged with the image's); a path
   the image has and the live root lacks gets an overlayfs whiteout (a
   character device 0:0, written by `mksquashfs -pf`, never on the build
   host's disk) at its highest such path. Anything it cannot hand to
   mksquashfs safely stays in the layer (only larger); a whiteout it cannot
   write stops it, and the build keeps the whole live root. So the live
   system is the same files as before: the installer, the live units,
   `live-identity`, `netcheck`, the boot screen's handover, releng's tools,
   and the installed system's files where they are the same. The layer is
   compressed as `airootfs.sfs` was (0037). `iso/build.sh`'s checks of the
   live root read it as the medium makes it (`live_cat`, `live_lls`): from
   the layer, else from the build's live root for the files the layer left
   to the image (compared byte for byte above).
3. **Copying the root to RAM is off by default with the image.** archiso's
   `copytoram=auto` copies the root image to RAM when the machine has
   2 GiB more than its size; with the image under the layer it would copy
   only the layer, and could not then let the medium go, since the image is
   still read from it. So `auto` means no copy here: the live root is read
   from the medium as needed (also what a machine with little memory
   wants). `copytoram=y` copies both, then lets the medium go, as before.
   The installer finds the medium again as it does today (ADR 0025); the
   medium stays mounted at `/run/archiso/bootmnt`.
4. **The install from such a medium.** Step 7 writes the image (ADR 0088).
   Its file-copy fallback reads the shared files (`shared.list`) from the
   live root itself, not from a second mount of `airootfs.sfs`, which no
   longer holds them; each file is still checked against its SHA-256 as it
   is copied. `root.tar.zst`, `boot.tar.zst` and `shared.list` all stay:
   removing them is S1d, and is not done here.
5. **When the medium carries it, measured on every build.** `make-image.sh`
   now prints, beside the image's size, how much of it btrfs uses (its
   superblock's `bytes_used`): `mkfs.btrfs --rootdir --compress --shrink`
   (btrfs-progs 7.3) leaves allocated chunks empty (one 333 MiB file of
   mixed text and libraries, made here: a 285 MiB image, 129 MiB of it
   used). It then decides with
   `root_image_carry` on what the ISO would really hold: the tree without
   the whole live root, plus the ESP image, plus the image, plus 64 MiB for
   xorriso, first with no layer at all (when even that does not fit, the
   layer is not built), then with the layer's real size. A fast ISO carries
   both under 2900 MiB (0037's medium test stick). A release ISO now may
   too (S1c), under 2048 MiB by the release margin (`ISO_MARGIN_MIB`,
   0045); `iso_size_check` stays the last word. The image and the layer go
   on together or neither does: `build.sh` refuses a medium with one
   without the other, checks that the marker, the image and the layer are
   in the signed manifest and that the layer's character devices are all
   whiteouts.
6. **What that gives today: neither ISO carries it.** By the numbers
   above, a fast ISO with the image would hold about 2126 − 1203 + 3229 +
   the layer; the layer is about the 798 MiB of live files the image does
   not have (2265 − 1467 MiB shared), some 400 MiB compressed. That is
   about 4500 MiB, and about 3800 MiB with `root.tar.zst` gone (S1d), both
   over 2900 MiB. The release image alone is over 2 GiB. So with today's
   package set and image this pull request's own ISO E2E still copies
   files, and its build log says by how much it misses. These are
   estimates; the build prints the real figures. What would close the gap,
   each for its own decision with Saman on the printed numbers: the image
   without its empty chunks (bytes used against size, now printed); S1d
   (713 MiB); for a release, a root of about a gigabyte less, or way (a)
   after all.

## What CI measures

The ISO build prints the image's size and use, the layer's counts and
size, the verdict and what `root.tar.zst` takes of it. When the medium
carries the image, the ISO E2E's live system checks that its root is that
image (an overlay whose lower is `root.btrfs`'s `@`, read-only from a loop
device on the medium's file, the layer over it) and that step 7 took the
block path (`NOTE step 7 (ADR 0088): the block image is written: ...`);
either failing is a FAIL. Without the image it says so in a NOTE. It also
notes how long the medium check took for how many bytes, measured, never
judged: with the image the check reads it too (it reads every file of the
medium, and the installer waits for its verdict), and step 7 reads it once
more before writing it (0088 decision 3). No install time is claimed here;
the CI E2E measures it, in a VM, said beside its number.

## Tests

- `tests/adr_0089_test.sh` (CI shell job, as root): this ADR; the layer's
  lists on small trees (what leaves, what stays, whiteouts, hard links,
  names, extended attributes, refusals); the layer built with mksquashfs;
  the layer and the image tree stacked with overlayfs as the initramfs
  stacks them, compared with the live root file by file; the initramfs
  handler in dash and busybox ash against stand-ins (the mounts, their
  order, copytoram, the fallback to archiso's handler, a rescue shell for a
  wrong marker or a missing image); `root_image_carry`'s release limit and
  `root_image_used`; the wiring of the build, the installer and the E2E.
- Rust (`steps`): with the marker, the shared files are read from the
  live root, never from a mount of `airootfs.sfs`.
- The ISO E2E, when the medium carries the image (see above).

## Consequences

The live initramfs always carries btrfs and overlay (btrfs was optional
before); its size budget (0035) is unchanged. A live system standing on
the image keeps it open on a loop device while step 7 writes the same
image to the disk: the target briefly has the image's file system UUID
before `btrfstune -M` gives it its own (0088 decision 2). Linux refuses to
register a second device with the UUID of a mounted single-device btrfs
(a "duplicate device" line in the kernel log) and the installer mounts the
target only after the change; this is not yet seen in a VM. archiso's
`checksum=y` and `verify=y` cover `airootfs.sfs`, the layer, not the image;
the medium check (0025) covers both.

## Amendment (2026-12-18): the release bound for the block image is kept

The release ISO's own check is now an 8 GiB safety cap (ADR 0045,
amendment of 2026-12-18): it is on archive.org, not a GitHub release file.
Decision 5's release bound for carrying the block image (2048 MiB less
`ISO_MARGIN_MIB`, 1984 MiB; `root_image_carry`) came from the old limit
but is kept as it is, now as this ADR's own bound: raising it would put
the block image (about 3.5 GiB, ADR 0233) on every release medium, which
changes what the release live system boots from and outgrows the 4 GiB
sticks of the medium test, a decision of its own. Its messages no longer
name GitHub. `iso_size_check` stays the last word on the ISO's size.
