# 0026. The ISO starts as Simurvan: no menu, no Arch, the name in Libron

- Status: accepted (2026-12-01, Saman); decision 3 amended by [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) (no cursor, status lines only on failure, the night on the console)
- Date: 2026-12-01
- Amends: [0023](0023-dual-boot-free-space-and-boot-look.md) (decision 5,
  the boot screen, now on the live ISO too), [0022](0022-native-installer.md)
  (how the live system reaches the installer)

## Context
Saman asked (2026-12-01) that the installer ISO stop looking like Arch's
while it starts. Today `iso/build.sh` takes archiso's `releng` profile with
its boot entries as they are: systemd-boot (UEFI) and syslinux (BIOS) show
a menu for 15 seconds titled *Arch Linux install medium*, with memtest and
other entries; the kernel's and systemd's messages scroll by, systemd says
*Welcome to Arch Linux!*; the console shows Arch's `/etc/issue`, the host
name `archiso`, the automatic login line and the message of the day before
the installer starts.

The installed system already starts as Simurvan: Limine with no menu
(`timeout: 0`), `quiet splash`, and Simurvan's own Plymouth theme, the name
in Libron (ADR 0023 decision 5). The ISO should start the same way.

## Decision
1. **Simurvan's own boot entries.** `iso/build.sh` removes releng's
   `efiboot/`, `syslinux/` and `grub/` and uses `iso/profile/efiboot` and
   `iso/profile/syslinux` instead: one entry, *Simurvan*, and one for a
   screen reader (*Simurvan, with a screen reader*, `accessibility=on`,
   no splash so speech works). No memtest, no other entries. The build
   refuses a boot entry that names Arch or lacks `fbcon=nodefer`, and the
   ISO read back must hold the same entries.
2. **No menu.** systemd-boot waits `timeout 0`: the default entry starts at
   once; a key held while it starts opens the menu (the entry can still be
   edited with `e`, for a person who needs `nomodeset`). syslinux starts the default at once (`PROMPT 0`);
   Shift or Alt held gives its `boot:` prompt.
3. **Nothing scrolls.** The main entry's command line has `quiet splash
   loglevel=3 udev.log_level=3`. The live initramfs gets the `plymouth`
   hook (after `udev`) and the live system the `plymouth` package and
   Simurvan's theme, the same files as the installed system
   (`system/usr/share/plymouth/themes/simurvan`, copied at build time,
   not duplicated). From the firmware's logo to the installer, the screen
   shows only **SIMURVAN** in Libron with its turquoise light. The cursor
   is not hidden on the live system: a person may leave the installer for
   a shell.
4. **The live system calls itself Simurvan.** `/etc/os-release`
   (`NAME="Simurvan"`, `ID=simurvan`, `ID_LIKE=arch`, `VARIANT_ID=live`),
   so systemd's line reads *Welcome to Simurvan!* (hidden by `quiet`, shown
   if something fails); `/etc/issue` says Simurvan; the host name is
   `simurvan`. They are written by a build-time pacman hook
   (`80-simurvan-live.hook`, before the initramfs is made, removed from
   the live system like releng's own build hooks), because the files
   belong to packages and cannot be laid over them before pacstrap.
   `simurvan doctor` passes `ID=simurvan` with `ID_LIKE=arch`.
5. **Straight into the installer.** tty1 logs in without a word
   (`agetty --skip-login --noissue --nohostname --nonewline`, `~/.hushlogin`);
   the message of the day is shown only when the installer is left for the
   shell.
6. **Not changed:** archiso's directory on the medium (`/arch`), its
   kernel parameters (`archisobasedir`), and the boot loaders themselves;
   none of them is seen while the ISO starts. The BIOS loader still prints
   its own one-line banner (ISOLINUX), which it writes before reading any
   configuration; BIOS is not an install target (ADR 0005).

## Consequences
- The ISO and the installed system start the same way, as Simurvan.
- A machine that needs a kernel option (`nomodeset`) needs a key held at
  start to reach the menu; docs/ISO.md says how.
- The end-to-end test cannot rely on a key reaching a hidden menu in
  time (keys sent by QEMU while the firmware hands over to the loader are
  lost; the first run of this ADR's test showed it). It boots a copy of
  the ISO whose default entry, in the ESP, has the test's script and a
  serial console added to its options (`tests/e2e/iso-esp.sh`), checks
  that nothing named Arch appeared before the live system spoke, and
  checks the live system: the entry used is Simurvan's, `quiet splash`,
  the theme in the live initramfs, os-release, issue and host name.
- Messages from the initramfs and early boot are hidden; errors still
  show, and Plymouth gives the console back on failure.

## Amendment (2026-12-01)
Since ADR 0021's ISO amendment the ISO's UEFI loader is Limine, not
systemd-boot. Decision 2 becomes: Limine waits one second with
`quiet: yes`, showing nothing; a key pressed in that second opens the
menu. The entries keep their source (`iso/profile/efiboot/loader/entries`),
from which `iso/build.sh` writes `limine.conf`.

## Rollback
Restore releng's boot directories in `iso/build.sh` and drop the hook;
nothing on installed systems depends on this ADR.
