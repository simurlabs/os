# 0175. An ISO kept as a file is attached again after copytoram

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Adds to [0089](0089-the-live-system-boots-from-the-system-image.md) (the
  live initramfs's handlers) and to the medium search of
  `hooks/simurvan-medium`; keeps [0092](0092-the-medium-search-never-writes-to-a-disk.md)
  whole. Their bodies are not edited.

## Context

On Saman's laptop, with the release ISO v0.1.0-alpha.1 kept as a file on a
Ventoy stick (Limine boot, so Ventoy injected nothing: `dmsetup ls` empty,
the kernel command line ours, no `copytoram=`), the installer stopped:
`simurvan-installer --has-image` exited 2 ("the medium was not found") and
the boot-time medium check said the same. What the machine showed:

- `hooks/simurvan-medium`, step 3, found the ISO as a file on `/dev/sda1`
  (exFAT, label Ventoy), kept that partition mounted read-only at
  `/run/simurvan/host`, attached the file with `losetup -r -f --show` as
  `/dev/loop0` and recorded `/dev/loop0` (and `7:0`) in
  `/run/simurvan/medium-device`.
- The live root was archiso's: `/run/archiso/copytoram` (tmpfs),
  `/run/archiso/airootfs` a squashfs on `/dev/loop1` backed by
  `/run/archiso/copytoram/airootfs.sfs`, no `/run/archiso/bootmnt`, no
  `/run/simurvan/image-root`; `losetup -a` listed loop1 alone.
- The live system read the record, found the node `/dev/loop0` still there,
  and `mount -o ro /dev/loop0` failed: "can't read superblock" (dmesg:
  `EXT4-fs (loop0): unable to read superblock`, mount trying each type on
  an empty device).
- `losetup -r /dev/loop0 /run/simurvan/host/simurvan-2026.12.15-x86_64.iso`
  and a restart of `simurvan-medium-check` gave "The USB stick is intact and
  signed by Simurvan's release key".

**Why archiso's handler ran, not the layered one.** The release ISO carries
no `arch/x86_64/airootfs.layer`: its build (ISO run 49524782699, job "Build
the release ISO") logged "the block image (2693 MiB) stays off the release
medium: the ISO would come to about 3572 MiB with it, over 1984 MiB" and
"the live root is airootfs.sfs alone". That is ADR 0089 decision 6 working
as decided, not a second fault: `simurvan_live_mount_handler` hands a medium
without the marker to `archiso_mount_handler`, the medium being a loop device
or not. A pull request's fast ISO carries the image and the layer, takes the
layered path with copytoram off, and keeps the medium mounted; ISO E2E
boots it as a CD-ROM, which archiso never copies to RAM by itself, and never
as a file. So no test could see this.

**Why the medium went.** archiso's `copytoram=auto` becomes `y` for an
`airootfs.sfs` under 4 GiB on a machine with 2 GiB more memory than that, on
anything but an optical drive, so on most real machines. After copying it
runs `umount -d /run/archiso/bootmnt` (mkinitcpio-archiso, `hooks/archiso`).
With `-d`, util-linux's umount frees the loop device it unmounted whoever set
it up: step 3's loop0. A device of its own (dd, Etcher, Rufus) or Ventoy's
`/dev/mapper/ventoy` outlives that umount; a loop device does not, and its
node stays, attached to nothing or, later, to another file. Our own layered
handler does the same `umount -d` with `copytoram=y`. The changelog's claim
that an ISO kept as a file was found again after copytoram held for the
record, never for what the record named.

## Decision

1. **The record names the file.** `/run/simurvan/medium-device` is three
   lines: the device, its `MAJOR:MINOR`, and, when step 3 found the ISO as a
   file, that file's path relative to `/run/simurvan/host` (else an empty
   line). A two-line record reads as before. A third line that is not a
   plain relative path (absolute, `.` or `..`, an empty component, a
   control character) makes the whole record no record: the medium is not
   found, and says so.
2. **Only a loop that holds the file is the medium.** For a recorded file
   the live system (`medium::locate`, behind `device`, `mount` and
   `disks::boot_disk`) takes a loop device only when the kernel says it is
   attached read-only to that file (`/sys/block/loopN/loop/backing_file`,
   `/sys/block/loopN/ro` = 1): the recorded one while it still holds it,
   else the first one, by number, attached since; else it attaches the file
   again with `losetup -r -f --show`, as the initramfs did. A node that
   exists is no longer taken for a medium.
3. **Every such loop is proved.** Its ISO 9660 UUID, read with
   `blkid -p -o value -s UUID` as the initramfs read it on the file, must be
   the boot's `archisosearchuuid`; a loop it attached that fails is detached
   again, and the medium is not found, saying which UUID it held. The
   medium check then proves every file against the signed manifest, as
   before (ADR 0025, 0146).
4. **Nothing is written to a disk.** The file is read through a read-only
   loop, on a partition the initramfs made read-only at the block layer and
   mounted with no journal replay (ADR 0092); attaching or detaching a loop
   writes nothing to the stick.
5. **Once per boot, and the record stays the initramfs's word.** The
   installer and the medium check look for the medium many times; the
   second look finds the loop the first attached (decision 2), so the file
   is attached once. The record is never rewritten.

## Alternatives

- **A second loop in the initramfs.** Step 3 could attach the file twice and
  record the loop archiso never mounts, so its `umount -d` frees the other:
  one line of shell, no Rust. It rests on which device archiso happens to
  detach today, leaves the live system trusting a loop by its name with
  nothing to show it still holds the file (a number freed by anything else
  is reused for another file), and does nothing for a loop let go any other
  way.
- **No copytoram for a loop medium.** Setting `copytoram=n` when step 3 found
  a file would keep the medium mounted, but it changes how the system boots
  (the RAM copy archiso and users expect) for one kind of stick, and a
  `copytoram=y` typed on the command line would bring the fault back.
- **archiso's hook without `-d`.** That is carrying a fork of
  mkinitcpio-archiso for one flag.
- **Rewriting the record after attaching.** It would give the same single
  attach, but the record would no longer be what the initramfs found;
  asking the kernel (decision 2) gives it without writing anything.

## Consequences

- On a Ventoy or other multiboot stick after copytoram, the installer finds
  the medium, the medium check runs, and the install stays offline; the
  boot disk is again the stick itself (with the loop gone `boot_disk` found
  none, and ADR 0099's net refused every removable disk instead).
- The live system keeps one more read-only loop device attached for the
  boot (two, should the medium check and the installer attach it at the same
  moment; both are proved, and later looks take the first). The stick's partition stays mounted at `/run/simurvan/host`, as
  before; a stick pulled out is still no medium.
- What proves it: unit tests in `medium.rs` and `disks.rs` (they fail on the
  code before this ADR) and `tests/adr_0175_test.sh` for the record (in dash
  and busybox ash). Not yet shown on real hardware with this change, and ISO
  E2E boots no ISO kept as a file (a fixture for one is work of its own). To see it: write the ISO as a
  file onto a Ventoy stick, boot it on a machine with more than about 4 GiB
  of memory, and check that `/run/archiso/copytoram` exists, that
  `/run/simurvan/medium-device` has the file on its third line, that
  `simurvan-installer --has-image` exits 0, and that the installer says the
  stick is intact and signed by Simurvan's release key.

## Amendment (2026-12-22): the medium check keeps its mount while the installer looks at the medium

With the medium found again after copytoram, a run from a Ventoy stick
reported the medium damaged: "simurvan/image/shared.list cannot be read
(No such file or directory)". The check (`simurvan-medium-check.service`,
`PrivateMounts=yes`) and the installer (the live system's mount
namespace) both mount the medium at `/run/simurvan/medium-mnt`, a
directory of the one `/run` both namespaces share. Each `Mounted` dropped
by the installer (`image::on_medium`, `image::present` and the install's
own looks) unmounted its mount and then removed that directory. In the
installer's namespace it was then an empty directory, so the rmdir
succeeded, and the kernel's rmdir lazily detaches every mount on a
removed directory in every other namespace (Linux 3.18, "vfs: Lazily
remove mounts on unlinked files and directories"). The check's mount went
with it: the file it had open read to its end, and the next file it opened
was not there. This hit every boot where the check had to mount the medium
itself (copytoram let it go), not only an ISO kept as a file; a CD-ROM
boot and the layered live root (ADR 0089) keep archiso's mount and never
reach it.

Decision: dropping our own mount only unmounts it; `/run/simurvan/medium-mnt`
stays, empty, until the live system shuts down. Removing it gained
nothing and took the medium from whoever else stood on it. Unit tests in
`medium.rs` prove it with a stand-in for the kernel's rule (they fail on
the code before this amendment). Not checked: a real USB boot with
copytoram. Left for later: a mountpoint of the check's own, so the two
namespaces never share one directory.
