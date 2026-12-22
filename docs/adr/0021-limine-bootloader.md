# 0021. Limine is Simurvan's boot loader

- Status: accepted (2026-11-30, Saman); implementation pending (ROADMAP phase 1A). Until every phase 1A item is ticked, installed systems keep systemd-boot and ADR 0010. Amended by [0059](0059-the-removable-path-keeps-a-known-good-config.md) (the removable path's own config)
- Date: 2026-11-30
- Supersedes: [0010](0010-fallback-boot-entry.md) (fallback boot entry), once phase 1A is done
- Amends: [0009](0009-update-journal.md) (recovery), [0012](0012-dated-arch-snapshots.md) (the pinned version comes from the snapshot)

## Context
Saman asked (2026-11-30) for Limine as the official boot loader of
Simurvan, with an update and recovery design that is proven on real UEFI
boots rather than assumed.

What Simurvan has today (read from the code, not the docs):
- archinstall installs **systemd-boot** (`bootloader_config` in
  `iso/profile/airootfs/usr/local/lib/simurvan/archinstall-config`). The ESP
  is the first partition, 1 GiB FAT32 at 1 MiB, mounted at `/boot`; the
  kernel, microcode and initramfs live on it. Root is btrfs with `@`,
  `@home`, `@snapshots`, `@log`, `@pkg`, mounted by name.
- `crates/simurvan-system/src/fallback.rs` (ADR 0010) copies the normal
  entry's files to content-named copies in `/boot/simurvan-fallback/`,
  writes `loader/entries/simurvan-fallback-<hash>.conf` and makes it the
  default with `bootctl set-default` (the `LoaderEntryDefault` EFI
  variable) for the length of an update; `disarm` clears it.
- `boot.rs` keeps a copy of `/boot` in every snapshot and restores it on
  rollback; `layout.rs` and `update.rs` read `/boot/loader/entries/*.conf`
  (subvolume pins, health check "every file an entry names exists").
- The ISO boots with archiso's `uefi.systemd-boot` / `bios.syslinux`; the
  ISO end-to-end test boots the ISO with QEMU `-kernel` (not its EFI
  loader) and the installed disk through OVMF.
- Nothing today recovers from a kernel that installs fine but **fails to
  boot**: ADR 0010 covers an update cut off half way, not a bad new kernel.

What Limine offers, from its own documentation (v12.x `CONFIG.md`,
`USAGE.md`, `ChangeLog`, read 2026-11-30):
- Reads its config from the ESP: first `<EFI app dir>/limine.conf`, then
  `/boot/limine/limine.conf`, `/boot/limine.conf`, `/limine/limine.conf`,
  `/limine.conf`; the first found wins.
- Linux entries: `protocol: linux`, `path:` (kernel), `module_path:`
  (initramfs, repeatable), `cmdline:`. Paths like `boot():/vmlinuz-linux`,
  optionally suffixed `#<blake2b>`; a mismatch panics unless
  `hash_mismatch_panic: no`. Limine reads FAT and ISO 9660, not btrfs: the
  kernels stay on the ESP.
- Boot Loader Interface on UEFI: `LoaderEntryOneShot` (one boot),
  `LoaderEntryDefault` (persistent; **only consulted when `default_entry`
  is not set** in the config), `LoaderConfigTimeout(OneShot)`,
  `LoaderEntries` / `LoaderEntrySelected` (12.7.0). `remember_last_entry`
  outranks both.
- **No boot counting**: nothing like systemd-boot's `+tries` names. A
  default that changes by itself after a failed boot does not exist.
- Pinned version: the snapshot's `limine` package, **12.11.1-1** on
  `2026/11/28` (extra.db of that day). It moves only with the snapshot.

## Decision
1. **Limine, UEFI x86_64 first.** BIOS, aarch64 and Secure Boot are out of
   scope for phase 1 and not claimed. The package is Arch's `limine` from
   the dated snapshot (ADR 0012), not a build of our own; a Limine change
   arrives only with a snapshot move whose tests pass.
2. **Layout on the ESP** (unchanged partition: 1 GiB FAT32, `/boot`):
   - `/EFI/simurvan/BOOTX64.EFI` with a firmware boot entry (efibootmgr),
     and `/EFI/BOOT/BOOTX64.EFI` (the removable path, for firmware that
     loses its entries). Neither directory holds a `limine.conf`.
   - One config, `/limine/limine.conf`, which both binaries find.
   - `/vmlinuz-linux`, `/initramfs-linux.img`, microcode: where pacman and
     mkinitcpio put them.
   - Two fixed fallback slots, `/simurvan/slot-a/` and `/simurvan/slot-b/`,
     each a kernel, microcode and initramfs.
3. **The config is static.** It always lists, in this order: *Simurvan*
   (the current kernel), *Simurvan, previous kernel A*, *… B*, *Simurvan,
   fallback initramfs*. It has no `default_entry` and no
   `remember_last_entry`, so `LoaderEntryDefault` decides. The config is
   written at install, at migration and when the kernel command line
   changes, never during an update; each write goes to a new name, is
   synced, read back and parsed by our own validator, and is then moved
   into place with the FAT rename sequence ADR 0010 proved (sync the file
   under its new name, then its directory). The previous config is kept
   as `/limine/limine.conf.prev`.
4. **One module owns it all**: `simurvan-system::limine` (new). It writes
   and validates the config, fills the slots, reads and writes the Loader*
   EFI variables directly in efivarfs (no `bootctl`, whose `set-default`
   expects systemd-boot), installs and updates the EFI binary, and checks
   ESP space and mount. The installer, `simurvan update`, recovery,
   rollback and doctor call it; nothing else runs `limine` or edits the
   ESP.
5. **Before an update** (replaces ADR 0010's arm): the slot that is not
   the default gets a copy of the running kernel's files (content checked,
   synced, an identical copy reused, never a file overwritten in place),
   then `LoaderEntryDefault` points at that slot. A cut-off update boots
   the pre-update kernel, exactly as ADR 0010 does today. Not enough ESP
   space for a slot: the update does not start.
6. **First boot of a new kernel is a trial.** When an update changed the
   kernel or initramfs and verified, the default **stays** on the previous
   kernel's slot and `LoaderEntryOneShot` names *Simurvan* for one boot.
   The trial entry's command line adds `panic=10 rd.shell=0
   rd.emergency=reboot`, so a kernel panic or a failed initramfs reboots
   instead of waiting. When the new kernel boots and `simurvan-boot-check`
   (a new unit after `multi-user.target`) passes the health check,
   `LoaderEntryDefault` is cleared (the current kernel is entry 1) and the
   new kernel is "blessed". A trial that never reaches the check boots the
   previous kernel next time; recovery records the failed trial in the
   update journal, and `simurvan status` and doctor report it. A hang with
   no reboot still needs a hand on the power button; the hardware watchdog
   (`RuntimeWatchdogSec`) is evaluated in phase 1A, not assumed.
7. **The Limine binary itself** is updated in two steps: the primary
   `/EFI/simurvan/BOOTX64.EFI` from the new package (written beside, synced,
   hash-checked, renamed), and the removable copy only after a boot through
   the new binary was blessed. One known-good binary always remains.
8. **Doctor** checks: Limine installed, binary hashes match the package,
   firmware entry present, config parses and names existing files, slots
   complete, `LoaderEntryDefault` names a real entry, ESP mounted, FAT
   clean (`fsck.fat -n`), free space for one more slot, no pending failed
   trial.
9. **Migration** from systemd-boot is part of phase 1A and tested from an
   installed systemd-boot system; ADR 0010 stays in force for it until
   then.

## Consequences
- The one thing Limine lacks, boot counting, is replaced by our trial
  boot, which depends on Limine consuming `LoaderEntryOneShot` once. That
  is verified on OVMF before anything else in phase 1A is built on it; if
  it does not hold, this ADR goes back to proposed.
- Two slots instead of content-named copies: about 2 × (kernel + initramfs)
  on the ESP, ~250 MiB today, inside the 1 GiB.
- `layout.rs` and `update.rs` read Limine's config instead of
  `loader/entries/*.conf`; the boot copy in snapshots (boot.rs) still covers
  the whole ESP, now including the config and slots.
- The ISO boots through Limine too (phase 1A); archiso has no Limine boot
  mode, so `iso/build.sh` adds Limine's EFI image itself. Risk: hybrid USB
  boot must be checked on real hardware as well as OVMF.
- Tests boot the real chain (OVMF → Limine → kernel); QEMU `-kernel` is
  never a stand-in for a Limine test.

## Amendment (2026-11-30): the pin, and four states never inferred from each other
- **The pin is written down.** `packaging/snapshot.conf` carries
  `LIMINE=<version>` next to `SNAPSHOT`; `packaging/move-snapshot.sh` sets
  both, so a snapshot move that brings a new Limine changes this line and
  the pull request runs `tests/limine/probe.sh` on it. The probe and
  `iso/build.sh` refuse a snapshot whose limine is not the pinned version.
  The simurvan-snapshot package installs the pin as
  `/usr/lib/simurvan-snapshot/pins`; doctor fails when the installed limine
  differs from it.
- **"Limine" is four separate facts**, read by `limine::state` and judged
  by doctor one by one:
  1. *installed*: the limine package, from pacman's database;
  2. *configured*: `/boot/limine/limine.conf` exists. A config alone proves
     nothing about how the machine booted (it can be stale);
  3. *registered*: a `Boot####` variable whose file path node is
     `\EFI\simurvan\BOOTX64.EFI` and which `BootOrder` lists (the load
     option is parsed, UEFI 2.10 §3.1.3; unreadable variables are "unknown");
  4. *running*: `LoaderInfo` says `Limine <version>`. Another loader's
     `LoaderInfo` (systemd-boot) is a failure on a machine set up for
     Limine; no `/sys/firmware/efi` is a failure; no `LoaderInfo` at all is
     reported as **unknown** (a warning), never as Limine.
- Doctor also checks the ESP as the update needs it: mounted at `/boot`
  (an fstab line with nothing mounted is a failure, not "no Limine"), FAT,
  not remounted read-only after a FAT error, and enough free space for the
  next update's slot copy.

## Amendment (2026-11-30): a corrupted kernel image never reaches a trial
Limine 12.11.1 given a kernel image without the Linux boot signature
stops at "PANIC: linux: Invalid kernel signature … Press a key to return
to menu" and waits; no timeout brings it back (Limine probe). So a trial
boot cannot be what catches a corrupted `vmlinuz`. The update's health
check requires every kernel a Limine entry starts to carry the x86 boot
protocol's `HdrS` at offset 0x202, and undoes the update otherwise, before
any reboot (ISO E2E, check S). The one-shot is still consumed: a power
cycle at that screen boots the default.

## Rollback
Until migration ships, nothing changes on installed systems. After it, a
machine can be moved back by reinstalling systemd-boot (`bootctl install`)
and restoring the snapshot's `/boot` copy, which still contains the
systemd-boot entries from before the migration; a documented procedure is
part of phase 1A.

## Amendment (2026-11-30): the previous kernel stays whole, and a failed trial ends
Found while writing the end-to-end test of a real `linux` package update.

- **The previous kernel's modules are kept.** pacman removes
  `/usr/lib/modules/<old>` with the old package, so the slot that starts
  the previous kernel (a failed trial, a cut-off update, the menu) reached
  the root on its initramfs and then had no modules: no network, no sound,
  no GPU or USB storage driver. A `PreTransaction` hook on
  `usr/lib/modules/*/vmlinuz` (`simurvan boot modules-save`, `AbortOnFail`)
  copies every installed kernel's modules aside (a reflink on btrfs, so no
  space until files differ); a `PostTransaction` hook
  (`simurvan boot modules-restore`, before the boot copy) puts back the
  directory of a kernel whose package went away, without `pkgbase` (it is
  not an installed kernel: no initramfs is built for it, the health check
  does not count it) and with `.simurvan-kept`. A kept directory is
  removed once neither the running kernel nor any kernel image a Limine
  entry starts is of its release (read from the image's setup header);
  when an image cannot be read, nothing is removed. `reboot needed` counts
  a running kernel whose directory is a kept copy.
- **The fallback is a kernel that booted.** When `LoaderEntryDefault`
  already names a complete slot (a trial pending, or failed), the next
  update arms that slot again instead of copying the current entry's files
  (an untried or failed kernel) into the other one.
- **A failed trial is answered** by the next kernel that boots as a trial
  (the boot check removes `trial-failed`), or by a rollback, which puts the
  snapshot's kernel in `/boot` and clears `LoaderEntryDefault`,
  `LoaderEntryOneShot`, the trial, the failed trial and the armed slot.
  Before, doctor's advice (roll back) left the failure on record for good.
- **A trial armed during a boot is judged by the next boot.** An update
  cut off while an earlier one's kernel files waited for their trial is
  undone by the recovery early in the boot that came up through the slot;
  those untried files are back, so the trial is armed again. The boot
  check of that same boot ran after the recovery and called it a failed
  trial (the ISO E2E found it). The trial marker now records the kernel's
  `boot_id` of the boot that armed it, and the boot check leaves a trial
  from its own boot alone.
- **A release that comes back installs.** A kept directory is files no
  package owns at the paths that release's package has, and pacman checks
  file conflicts before any hook runs, so installing that release again
  (after a downgrade away from the running kernel, the update back to it)
  failed with `exists in filesystem`. The ISO E2E found it. `simurvan
  update` now reads what the transaction installs while nothing has
  changed (`pacman -Sup`, then the downloaded file of the kernel's own
  package, recorded at keep time as `.simurvan-pkgbase`), moves each such
  directory to `/usr/lib/modules/.simurvan-stash` just before pacman, and
  after pacman drops it if the release is installed, or puts it back if
  not. A leftover stash is put back by the next update or blessed boot.
  A plain `pacman -U`/`-S` of that release, outside `simurvan update`,
  still meets the conflict; `simurvan update` is the supported way.
- Tested end to end (ISO E2E, boots 7 to 12): the fix after a failed
  trial keeps the slot that booted and answers the failure; Arch's own
  `linux` package replaces the release before it, its first boot is a
  trial and is confirmed, and the previous kernel's slot then runs with
  its own modules (the network card's driver loads, `modprobe` works).
  Removing kept modules once no entry starts their kernel is unit-tested.

## Amendment (2026-12-01): the ISO boots through Limine
archiso has no Limine boot mode, so `iso/build.sh` swaps the loader between
mkarchiso's two passes (the same gap that already writes the medium's
manifest, ADR 0025):
- **Which Limine.** The live system's package list gets `limine`, so
  mkarchiso's pacstrap installs it from the snapshot with its signature
  checked. The build refuses an airootfs whose limine is not `LIMINE=` of
  `packaging/snapshot.conf`: the ISO starts on the exact binary the probe
  proved and the installer installs.
- **Where.** In the ESP image firmware starts (`efiboot.img`, El Torito and
  the hybrid GPT's partition 2) and in the ISO 9660 tree (for a stick made
  by copying files): `EFI/BOOT/BOOTX64.EFI` and `BOOTIA32.EFI` become
  Limine's, `EFI/BOOT/limine.conf` is written, `limine/simurvan.png` is
  Simurvan's menu wallpaper, and systemd-boot's `loader/` is removed.
  Kernel and initramfs stay where archiso puts them (`/arch/boot/x86_64`
  on both), read by Limine as `boot():/`.
- **What it says.** `limine.conf` is generated from
  `iso/profile/efiboot/loader/entries/*.conf` after mkarchiso filled in
  the ISO's UUID, so the two entries of ADR 0026 (*Simurvan*, *Simurvan,
  with a screen reader*) keep one source and the same command lines.
  `timeout: 1` with `quiet: yes`: nothing is shown and the default starts
  after a second; a key pressed in that second opens the menu with
  Simurvan's look (ADR 0023 decision 4), where an entry can be edited
  (`nomodeset`). This replaces systemd-boot's `timeout 0` + held key
  (ADR 0026 decision 2), which Limine has no equivalent for: Limine's
  `timeout: 0` never shows a menu.
- **Checked.** The build reads the ISO back and the ESP image inside it:
  Limine's binaries byte-equal to the pinned package's, the config's two
  entries and command lines, no `loader/` and no systemd-boot. The ISO E2E
  boots the ISO from its El Torito image on OVMF and the live system checks
  `LoaderInfo` names Limine and that the Simurvan entry started (quiet,
  splash, no `accessibility=on`). `tests/e2e/iso-esp.sh` adds the test's
  options to the Simurvan entry's `cmdline:` in that ESP.
- **Not changed.** BIOS keeps syslinux (BIOS is not an install target,
  ADR 0005). Secure Boot stays refused (ADR 0025): the Limine binary is
  not signed.
- **Rollback.** Drop the swap step from `iso/build.sh`, `limine` from the
  live package list and the readback checks; mkarchiso's systemd-boot
  image is used again unchanged.

## Amendment (2026-12-01): moving a systemd-boot install to Limine, and back
Machines installed before 2026-11-30 boot through systemd-boot and the
ADR 0010 fallback. `sudo simurvan boot migrate` moves one to Limine;
`--back` returns. The move never leaves a machine that cannot boot:
- **Beside, not instead.** The snapshot's limine package (the pinned
  version, or the move is refused) is installed after `pacman -Sy` (a
  fresh install keeps no databases); slots A and B, the
  wallpaper and `/EFI/simurvan/BOOTX64.EFI` are written; the firmware gets a
  `Simurvan` entry, but systemd-boot stays first in `BootOrder`, and its
  files, entries and removable copy are untouched (the removable copy is
  also kept as `EFI/BOOT/BOOTX64.EFI.systemd-boot` for the way back). The
  Limine entries take the kernel files and command line of the systemd-boot
  entry this boot came through (refused for a fallback entry, another
  kernel or extra initramfs images).
- **One trial boot.** `simurvan/migration` on the ESP records the move
  (`state=trial`, the boot that wrote it, the firmware entry, the order
  before); then `limine.conf` is written, last, because a config on the
  ESP is what makes updates take the Limine path. `BootNext` names
  Limine's entry and `LoaderEntryOneShot` its trial entry (`panic=10
  rd.shell=0 rd.emergency=reboot`): a kernel that does not come up resets,
  and the firmware, `BootNext` spent, starts systemd-boot. Updates and the
  update fallback are refused while a move waits (`simurvan update`,
  doctor says so).
- **Answered by the boot check** (simurvan-boot-check, before Limine's own
  check): a later boot through Limine commits (Limine first in `BootOrder`,
  Limine's binary becomes the removable copy, `state=done`); a later boot
  through anything else undoes (config to `limine.conf.failed`, the
  firmware entry deleted, `state=failed`; doctor warns, nothing is lost).
  A move cut off before the config was written left systemd-boot in charge
  and can be run again.
- **The way back** (`--back`, after a committed move): systemd-boot first in
  `BootOrder`, its removable copy restored, Limine's firmware entry
  deleted, its config to `limine.conf.off` (updates use the ADR 0010
  fallback again), its slots and binary removed. The kernel files
  systemd-boot's entry names are the ones every update keeps current.
- **Tested.** Unit tests with failure injection (`migrate.rs`), and
  `tests/e2e/migrate-x86_64.sh` (ISO E2E job `migrate`): a fresh install
  turned into a systemd-boot one with no Limine; a move whose trial panics
  and is undone by itself; a move kept; `--back`; six boots through the
  real chain on OVMF, doctor at each step.

## Amendment (2026-12-22): what proves a boot through the new binary

- Decision 7 promotes the new binary to the removable copy only after a
  boot through it. Limine 12.11 sets `LoaderInfo` (`Limine 12.11.1`) but
  not `LoaderImageIdentifier`, and the boot check took `LoaderInfo`
  naming the installed package's upstream version as that proof. A
  rebuild of one upstream version (12.11.1-1 to 12.11.1-2) reports the
  same string as the previous binary, so a boot through the removable
  copy passed as one through the new binary, and the untried binary
  replaced the only known-good one (audit L1).
- The proof is now `LoaderImageIdentifier` naming `\EFI\simurvan\`, or a
  `LoaderInfo` brand that the binary at `/EFI/simurvan` carries and the
  removable copy does not (each binary carries its brand as
  `L"Limine <version>"`, UTF-16LE). When both copies carry it, `LoaderInfo`
  proves nothing: `simurvan/limine-pending` stays and the removable copy
  keeps the previous binary until the next upstream version, or a loader
  that names its image, proves a boot.
- Tested: `limine::tests::audit_l1_a_boot_through_the_old_copy_of_the_same_version_promotes_nothing`.
  Not checked on real firmware.
