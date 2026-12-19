# 0025. A medium that proves itself, and a hardware report before the disk

- Status: accepted (2026-11-30, Saman)
- Date: 2026-11-30
- Amends: [0022](0022-native-installer.md) (the installer's first screen and
  its preflight)

## Context
Saman asked (2026-11-30) for phase 1 work that makes the install
trustworthy on real machines, learning from how other installers are
structured without copying any of them: Simurvan's installer is its own,
in Rust (`crates/simurvan-installer`, `simurvan-install-core`).

What exists today:
- The ISO is built by archiso (`iso/build.sh`). mkarchiso already writes
  `airootfs.sha512` beside the root image, and archiso's initramfs can
  check it (`checksum=y`) or a GPG/CMS signature (`verify=y`,
  `cms_verify=y`). None of it is switched on: a stick with one bad sector
  in `airootfs.sfs` boots, and fails later, half-way through an install,
  in a way that looks like a Simurvan bug.
- Releases attach no checksum or signature for the ISO. A person cannot
  tell a corrupted download from a working one before flashing it.
- The installer's preflight (ADR 0022) checks the network and the disks.
  It says nothing about the machine itself: a GPU with no working driver,
  Wi-Fi with no firmware, Secure Boot on (out of scope in ADR 0021, so the installed system will not boot),
  a disk SMART says is failing. These surface after the install, as a
  black screen or no network, which is the worst moment.
- ISO E2E already requires no failed unit on the live system and on the
  installed system's first boot.

## Decision
1. **The medium proves itself before the disk is touched.** On the live
   system, a `simurvan-medium-check` service (part of
   `simurvan-installer`, Rust) streams every file of the boot medium that
   the install reads (kernel, initramfs, `airootfs.sfs`, the bundled
   packages in `/usr/local/share/simurvan`) against a manifest written at
   build time: SHA-256 per file, the manifest itself signed by the
   Simurvan release key (the key in `simurvan-keyring`). It runs in the
   background from boot, with its progress on the installer's first
   screen. The *Install* step stays locked until the verdict is *good*.
   A *bad* verdict names the file and says "write the ISO to the stick
   again"; nothing is written to any disk. The verdict is kept in `/run`
   for the session and copied to the installed system's install log.
   One file is not on the ISO byte for byte as built: xorriso writes an
   El Torito boot information table (bytes 8 to 63) into the BIOS boot
   image, `boot/syslinux/isolinux.bin`. Its manifest line is the SHA-256
   of the file with those bytes zeroed, and the check proves the table
   xorriso wrote: sector 16 for the primary volume descriptor, the file's
   length, the checksum of every word after the table, and zeros where it
   must have zeros. Only the image's own sector is taken as written.
2. **Signed ISO releases.** Every ISO on a GitHub release has
   `<iso>.sha256` and a detached `<iso>.sig` by the same release key, and
   `docs/INSTALL.md` says how to check both. The publish step refuses an
   ISO whose signature does not verify against the key in the repository.
   Release files are never replaced (the rule already used for packages).
3. **A hardware report before the disk.** The installer's first screen
   after the welcome shows what this machine needs, from `/sys`, `lspci`
   and `lsusb` data and `smartctl`, mapped to Simurvan's package list:
   GPU and the driver Simurvan will install (or "no supported driver"),
   Wi-Fi and Bluetooth with their firmware present or missing, Secure
   Boot state, firmware mode (UEFI required), disk health, RAM. Each line
   is *ok*, *note* or *stop*; only *stop* (BIOS-only firmware, Secure Boot
   on, a failing target disk) blocks the install, and says how to clear
   it. The report is saved as `/var/log/simurvan/hardware.txt` on the
   installed system and is what `simurvan doctor` and a bug report quote.
4. **Tests that break the medium on purpose.** ISO E2E gains a
   corrupt-medium scenario: one byte of `airootfs.sfs` changed, the
   installer must show the *bad* verdict, refuse to install, and the
   target disk's SHA-256 must be unchanged. A second scenario boots with
   Secure Boot reported on (OVMF with enrolled keys) and expects a *stop*
   line, nothing written. The hardware report's mapping is unit-tested
   from recorded `lspci`/`lsusb` outputs of real machines kept in
   `tests/fixtures/hardware/`.

## Consequences
- A bad stick is caught in minutes at the start, never half-way through.
- People can prove an ISO is Simurvan's before they write it.
- Hardware problems are said before the disk, in the person's terms, and
  the same report feeds `doctor` and bug reports (phase 1's bug-report
  item).
- The medium check reads the whole stick once: about 1 to 3 minutes on
  USB 3, longer on USB 2. It runs while the person reads the first
  screens, so it adds little waiting.
- The release key signs one more kind of file. Its handling does not
  change (CI holds it as a secret; it never leaves CI).

## Rollback
Each item stands alone. The medium check can be turned off with
`simurvan.medium_check=off` on the kernel command line (for a developer
booting a modified ISO); the release ISO never sets it. Signed releases
and the hardware report can be dropped by a later ADR without touching
installed systems.
