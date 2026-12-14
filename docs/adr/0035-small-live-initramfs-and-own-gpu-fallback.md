# 0035. A small, fast live initramfs; a fallback image with this machine's GPU only

- Status: accepted
- Date: 2026-12-03

## Context

Gap P1-7 measured both initramfs images Simurvan boots.

**The live ISO's.** archiso's releng profile builds it with network boot
(`archiso_pxe_*`), mkinitcpio's `block` and `filesystems` hooks and xz:
88,058,992 bytes (84.0 MiB). mkinitcpio puts files that are already
compressed (modules, firmware) and CPU microcode in an uncompressed early
archive: 66.0 MB there, 40.2 MiB of it modules (15.0 MiB network drivers,
7.8 MiB file systems), 18.6 MiB microcode and 4.2 MiB NIC firmware. The xz
main archive (21.7 MB) unpacks to 79.5 MB, with curl, OpenSSL's TLS
stack, Kerberos, NFS and NBD tools for network boot and every mount
helper (bcachefs alone 8.9 MiB). Unpacked, 145.5 MB. In a 512 MiB VM the
kernel took 1.27 s to unpack it. For reference, the third-party distro's ISO 4.5.0's live
initramfs is 99,068,397 bytes, zstd, 149 MB unpacked. Simurvan's goal is
to be clearly smaller and faster than both, and to show it with numbers
from its own E2E.

Size is not only speed. Limine needs one free block of memory as large as
the initramfs. Firmware with a fragmented memory map (seen on machines
with little memory and on some laptops) cannot hand over such a block;
the kernel then starts without an initramfs and panics, which looks like
a bad USB stick. And while the kernel unpacks, the image and its unpacked
files are both in memory: with 384 MiB, releng's image ended in
"Initramfs unpacking failed: write error" and a rescue shell (run
46990627685). Low memory under OVMF reproduces both independently of any
one firmware.

**The installed system's.** mkinitcpio 42.2's preset builds only the
autodetected image. The installer adds Limine's fallback entry only when a
fallback image exists, so installed machines have no fallback at all: a
machine whose disk moved to another controller, or whose autodetected
image misses a driver, has nothing to boot. mkinitcpio's classic fallback
(no `autodetect`) would bring it back, but its `kms` hook then adds every
GPU driver of the kernel and, through each one's firmware list, every
GPU's firmware: most of the image, for hardware the machine does not have.

## Decision

1. **The live initramfs has Simurvan's own hook list**
   (`iso/profile/airootfs/etc/mkinitcpio.conf.d/archiso.conf`, which
   replaces releng's file): `base udev plymouth simurvan-shell microcode
   modconf memdisk archiso simurvan-medium archiso_loop_mnt
   simurvan-storage keyboard`. Its one job is to find the medium, mount the live root image
   and hand over; everything else loads from the live root.
   - No network boot: Simurvan is not booted over a network, and those
     hooks bring every network driver, its firmware, curl, NFS and NBD.
   - No `filesystems` hook: `simurvan-medium` adds the file systems a
     medium can be on (and squashfs, the live root image's), not every
     file system and mount helper.
   - `simurvan-storage` instead of `block`: the same controllers, without
     network storage adapters (iSCSI and FCoE offload, network block
     devices). Their drivers depend on their cards' Ethernet drivers, so
     `block` alone brought Ethernet drivers and NIC firmware back (run
     46999167204: cnic, cxgb3).
   - No `kms` hook, as in releng: the boot screen draws on the firmware's
     framebuffer through the kernel's built-in simpledrm; the GPU's own
     driver loads from the live root.
   - zstd `-19`, modules kept compressed one by one: zstd unpacks several
     times faster than xz, and decompressed modules would take several
     times the memory on a small machine.
   - CPU microcode stays: only the early archive can load it.
2. **`iso/build.sh` holds the image to this.** It checks the hook list
   exactly, that the main archive is zstd, that both microcode vendors
   are in the early archive, that every module that reaches the medium
   and the keyboard is there (or built in), that no network-boot driver,
   network tool, mount helper or GPU driver or firmware is, that the boot
   screen is, and its size against `LIVE_INITRAMFS_BUDGET`.
3. **The live budget** is the measured size with headroom (see *Budgets*
   below). A change that grows the image past it adds something the live
   system does not need this early, or moves the budget here with the
   reason.
4. **Installed systems get a fallback image with this machine's GPU
   only.** Simurvan's preset (`/etc/mkinitcpio.d/linux.preset`) builds the
   default image as before and a fallback with
   `-S autodetect,kms -A simurvan-kms`: every storage and input driver, so
   it reaches the disk and types on any machine, and only the drivers of
   this machine's display devices. The `simurvan-kms` hook
   (`/etc/initcpio/install`, so a package upgrade does not rebuild every
   image) asks `simurvan machine gpu-modules`, which reads the modules
   bound to PCI devices of class `0x03` from sysfs. A display no driver
   took, or one built into the kernel, adds nothing and draws on the
   firmware's framebuffer.
5. **The fallback is a machine-state fact** (ADR 0029), so machines
   installed earlier get it with their next update, inside its snapshot
   pair:
   - mkinitcpio's untouched preset (its template for `linux`) or an older
     Simurvan one is replaced; any other preset is the admin's and kept.
   - The update builds the fallback image alone (`FALLBACK_BUILD`), not
     with `mkinitcpio -p linux`, which would write the default image again
     and hide what the update's packages did to it from the health check.
   - The image is read back (`lsinitcpio -l`): one that carries a driver
     of a GPU this machine does not have is built again.
   - Limine gets a fallback entry copied from the current one with the
     fallback image as its initramfs. The config from before is kept once
     per update, so two facts changing it still undo to the original.
   - With too little room on the EFI partition for `FALLBACK_BUDGET` plus
     the update's headroom, the fact is `blocked`: the update goes on
     without it, and `simurvan state` and doctor say what to free.
6. **An undone update leaves no fallback image behind.** The undo puts the
   Limine config back before the kernel files, and the restore of `/boot`
   removes kernel files no entry names, so a fallback image the undone
   update built is removed with its entry.
7. **Doctor forecasts the EFI partition.** Beyond the room for the next
   update's slot copy (a refusal, as before), it warns when a kernel
   upgrade after it could run out of room: the slot copy, the headroom,
   then a new kernel and both its images written beside the old ones (a
   fallback not built yet counts at its budget).

## Budgets

Measured by the CI ISO build (`iso/build.sh` prints the live size) and the
install E2E (`tests/e2e/iso-guest.sh` prints the fallback size):

| Image | Measured | Budget |
| --- | --- | --- |
| Live initramfs | 50,177,215 bytes (47.9 MiB), 88,105,331 unpacked (run 47002518049) | `LIVE_INITRAMFS_BUDGET` = 56 MiB, `LIVE_UNPACKED_BUDGET` = 96 MiB |
| Fallback image (QEMU, bochs) | 69,035,660 bytes (65.8 MiB), 976 modules (run 47002518049) | `FALLBACK_BUDGET` = 80 MiB |

Each budget is the measured size with room for what later kernels and
microcode add (about 8 MiB, 17%, for the live image; 14 MiB, 21%, for
the fallback image, which carries the full module set of every storage
and input driver). A change that crosses one adds something the image
does not need, or moves the budget here with its reason. The fallback
budget is also the room the `fallback` fact and doctor's forecast count
on the EFI partition, so it stays close to what the image takes.

## Consequences

- The live image is 50,177,215 bytes instead of releng's 88,058,992 (43%
  smaller, about half of the third-party distro's ISO 4.5.0's 99,068,397), and 88.1 MB
  unpacked instead of 145.5 MB (third-party distro's ISO: 149 MB). Its main archive
  unpacks in 0.104 s instead of 1.05 s on the same host (third-party distro's ISO:
  0.123 s). In the 512 MiB VM the kernel unpacks it in 0.12 s instead of
  1.27 s, and /init starts 1.15 s after the kernel instead of 2.06 s; the
  installer answers at 512 MiB after 43 s (46 s before) and at 768 MiB
  after 41 s (45 s). At 384 MiB the ISO now reaches its installer (46 s),
  where releng's image ended in "Initramfs unpacking failed: write error".
  Runs 46990627685 (before) and 47002518049 (after); Simurvan's boot
  screen was on screen at 384, 512 and 768 MiB.
- A legacy BIOS boot of the ISO has no GPU driver before the live root;
  the boot screen there depends on the framebuffer the loader set. UEFI,
  which Simurvan's Limine requires to install, is what the E2E proves.
- A machine whose GPU is replaced by another vendor's keeps a fallback
  without the new driver until the next image build on the new hardware;
  it still reaches the disk and draws on the firmware's framebuffer.
- A machine whose own GPU driver is large (NVIDIA's with its GSP firmware)
  gets a larger fallback: the budget is the VM's, and the room check uses
  it as an estimate, not a limit on that machine.

## Test

- Unit: GPU modules read from a fake sysfs (only bound display devices,
  dashed names, no sysfs); foreign GPU drivers found in a listing; the
  fallback fact on an older machine, an admin's preset, no room (blocked,
  the update not failed), an image with another GPU's driver, two facts
  changing the config, and an undo that leaves no fallback image; doctor's
  forecast with fixture sizes.
- `tests/iso_test.sh`: the hook list `iso/build.sh` checks, no network
  boot, `filesystems`, `kms`, `autodetect` or `block` hook, zstd, squashfs from
  `simurvan-medium`, the size budget.
- ISO build: every check of decision 2.
- Install E2E: the fallback image has bochs and every storage and input
  driver, no other GPU's driver or firmware, within `FALLBACK_BUDGET`, and
  its Limine entry; the older-machine stage removes preset, image and
  entry, and the real update brings them back; the undone update D leaves
  no fallback image.
- Low-memory E2E (`tests/e2e/lowmem-x86_64.sh`): the live ISO at 384, 512
  and 768 MiB reaches its installer, which refuses on its event stream for
  too little memory, with Simurvan's boot screen on screen; it prints the
  initramfs size and the kernel's unpack times.

## Amendment (2026-12-03): a virtio GPU's driver, and GPUs that are not PCI display controllers

Decision 4 read the modules bound to PCI devices of class `0x03`. For most
GPUs that is the GPU driver (amdgpu, i915, nouveau, qxl, bochs, vmwgfx).
A virtio GPU is different: its PCI function (QEMU's virtio-vga, class
`0x030000`, or virtio-gpu-pci, `0x038000`) is bound by the bus driver
`virtio-pci`, and `virtio_gpu` drives the virtio device under it. Its DRM
card's device is the PCI function itself (run 47133617356: card1's device
`0000:00:02.0`, driver virtio-pci), so on a virtio GPU
`simurvan machine gpu-modules` said only `virtio_pci`.

The suspected boot bug was not there: the GPU E2E built the fallback on
both virtio GPUs and it held `virtio-gpu.ko` all the same, added by
mkinitcpio's `block` hook, which takes the virtio drivers (runs
47127891064 and 47133617356, `mkinitcpio -v`). The fallback did not
depend on `gpu-modules` for it, only on that hook.

`simurvan machine gpu-modules` now names what this machine's GPU really
needs, whatever another hook does:

- for each PCI display controller, also the drivers of the virtio devices
  under it (`virtioN`): `virtio_gpu` beside `virtio_pci`;
- every DRM card (`/sys/class/drm/cardN`, not its connectors or render
  nodes): the module of its device's driver, for a GPU that is no PCI
  display controller (a USB display's `udl`, an ARM machine's platform
  GPU). A built-in one (the firmware framebuffer's `simpledrm`) adds
  nothing, as before.

Test: Rust, a fake sysfs laid out as run 47133617356 saw virtio-vga gives
`virtio_gpu` and `virtio_pci`; a USB display with no PCI display device
is found by its card; connectors and render nodes are not cards. GPU E2E:
on the virtio-vga and virtio-gpu-pci cases the guest builds the fallback
image as the preset does (`-S autodetect,kms -A simurvan-kms`), prints
each card's driver, the hook that added `virtio-gpu` and the image's DRM
modules (`FALLBACK` lines), and fails unless `gpu-modules` names
`virtio_gpu` and the image holds it.
