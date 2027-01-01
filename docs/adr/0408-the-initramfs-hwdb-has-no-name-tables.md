# 0408. The initramfs' hardware database has no name tables

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0023 (the installed system's boot images), ADR 0328 (the boot screen's keymap hook, the same drop-in pattern), ADR 0394 (the login bench)

## Context

mkinitcpio's `systemd` hook copies the machine's whole compiled hardware
database (`/usr/lib/udev/hwdb.bin`, and `/etc/udev/hwdb.bin` when there is
one) into every boot image. Most of it is compiled from the `20-*.hwdb`
sources: the vendor and model names of USB, PCI, OUI, ACPI, Bluetooth and
SDIO devices (9.4 MB of the 9.8 MB of `.hwdb` sources in systemd's tree, 96%).
udev uses those names only to set `ID_VENDOR_FROM_DATABASE` and
`ID_MODEL_FROM_DATABASE`, which nothing in the initramfs reads. An audit
of boot time listed the slimmer database as one of the remaining gaps:
every boot unpacks it, and every image rebuild compresses it.

## Decision

1. **`simurvan-hwdb`** (`/etc/initcpio/install`, appended to the hooks by
   `/etc/mkinitcpio.conf.d/zz-simurvan-hwdb.conf`, so it runs after the
   `systemd` hook) compiles, with `systemd-hwdb --root=DIR --usr update`
   in a temporary root, a database from every source but `20-*`: the
   keyboard's keys, input devices, TPM, block devices, sensors and every
   other table that changes how a device behaves, and the machine's own
   `/etc/udev/hwdb.d`. It replaces each database the image already holds
   (udev reads `/etc`'s before `/usr`'s), and adds none the image did not
   have.
2. **Never none, never less:** the machine's masks (a link to
   `/dev/null` or an empty file in `/etc/udev/hwdb.d`, which turn the
   vendor's table of that name off) go into the temporary root as empty
   files, the same mask there; when any source cannot be copied or the
   database cannot be built, the image keeps the full one.
3. **The login bench says it:** `k_initrd` (kernel start to the
   initramfs' systemd: the kernel's start, the image's unpacking among
   it), `k_root` (kernel start to the installed system's systemd: the
   initramfs done) and `initramfs_kb` (`/boot/initramfs-linux.img`'s
   size), from systemd's own timestamps.

## Consequences

The boot image is smaller by most of the database. The login bench
(run 53077823541: six boots a side, interleaved, the first of each
reported apart and five in the medians; main's ISO of run 53039727158
against this change's) measured `initramfs_kb` 14697 to 12452 (-2245 KB,
15%, the same on every boot); `k_initrd` -21 ms [-34, +23] and `k_root`
-10 ms [-51, +19], both within the runner's noise, so no change in boot
time is claimed. The installed system's udev still reads the full
database after the switch to the real root, so device names in the
running system are unchanged. Here, not in `/usr/lib/initcpio`: a file
there rebuilds every image on each upgrade of the package that ships it.

## Tests

- `tests/initramfs_hwdb_test.sh`: the hook against a stand-in machine and
  a stand-in `systemd-hwdb`: no name table, every other table and the
  machine's own, only the databases the image holds replaced, `/etc`'s
  too, the machine's masks kept, a failed copy or build leaves the full
  one, no temporary root left, the drop-in, the bench's keys (7 failed
  before, 16/16 after).
- The real image and boot: the login bench, before (main's ISO) and after
  (this branch's), its `initramfs_kb`, `k_initrd` and `k_root` rows.
