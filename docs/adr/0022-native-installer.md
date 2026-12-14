# 0022. Simurvan's own installer on the ISO

- Status: accepted (2026-11-30, Saman); implementation pending (ROADMAP phase 1B). Until every phase 1B item is ticked, the ISO keeps `simurvan-install` with archinstall (ADR 0007). Decision 5's typed disk path superseded by [0069](0069-the-summary-replaces-the-typed-disk-path.md) (the summary and its second question). Decision 5's "device-mapper device ... never offered" superseded by the installer as built (audit IL-08, IC-15): LVM volumes, RAID arrays, unlocked LUKS containers and other device-mapper devices that are active but not mounted, on the chosen disk alone, keep it offered and are stopped by the erase; a mounted one or active swap still refuses the disk, and one shared with another disk refuses both
- Date: 2026-11-30
- Supersedes: [0007](0007-iso-installer-uses-archinstall.md) (the ISO installer drives archinstall), once phase 1B is done
- Depends on: [0021](0021-limine-bootloader.md) (Limine)

## Context
Saman asked (2026-11-30) for an installer of Simurvan's own on the official
ISO: the usual model (download the ISO, write it to a USB stick, boot it,
start the installer, reboot into Simurvan through Limine), simple and
approachable, with its own look, words and flow. No install without USB, no
install from a running Linux, no kexec or online bootstrap.

Today (read from the code): `iso/profile/airootfs/usr/local/bin/simurvan-install`
(bash, ~450 lines) asks a few questions, writes an archinstall config
(`archinstall-config`, Python) and runs archinstall, then adds what
archinstall does not do: packages downloaded ahead (ADR 0019), the
simurvan repository and keyring, the simurvan package, snapper with
`@snapshots`, fstab without `subvolid=`, greetd. Nothing touches a disk
until the disk path is typed back. `--answers` drives it unattended for the
ISO end-to-end test (about 2 minutes plus downloads). archinstall installs
systemd-boot and has no supported way to install Limine the way ADR 0021
lays it out (two slots, a static config, our EFI paths), and its config
format moves between releases (ADR 0007's own warning).

## Decision
1. **A Rust installer**, new crates in the workspace:
   - `simurvan-install-core` (library, no UI): hardware preflight, disk
     discovery, a typed install plan, the steps that carry it out, and a
     resumable journal. Disk and system commands go through the existing
     `Exec` trait of `simurvan-system`, so every step runs against a fake in
     unit tests. It reuses `simurvan-system` for the btrfs layout, snapper,
     the `/boot` copy and Limine (ADR 0021): one implementation each,
     shared with `update`, `rollback` and doctor.
   - `simurvan-installer` (binary): the interface, and `--answers FILE` for
     unattended installs (the same plan, read from a file; the end-to-end
     test keeps using it).
2. **The interface is a terminal UI**, started on tty1 of the ISO. It needs
   no GPU driver, no Wayland compositor and no Quickshell, works over a
   serial console in CI, and keeps the ISO small. A graphical installer can
   come later on top of the same core; it is not phase 1. The TUI is built
   with `ratatui` and `crossterm`, used by the UI crate only (justified in
   the pull request that adds them; the core takes no new dependency).
3. **Its own identity**: Simurvan's name in Libron, the Chini palette and
   wording of our own. The flow is: *Simurvan* (welcome; preflight results)
   → *Where* (disk) → *You* (name, user, password, time zone, keyboard) →
   *Look again* (everything that will happen, with the disk's path, model,
   size and current partitions, and what will be erased) → *Installing*
   (steps with progress) → *Done* (verification, reboot). The third-party distro's
   installer is at most the reminder that installing can be simple: no
   code, assets, layout, wording, documentation or flow of it is used.
4. **Phase 1 installs on a whole disk** (clean install). Plan: GPT, ESP
   1 GiB FAT32 at 1 MiB, the rest btrfs with `@`, `@home`, `@snapshots`,
   `@log`, `@pkg` (today's layout, `simurvan-system::layout`), mounted by
   name; base system with pacstrap from the snapshot (ADR 0012) and the
   packages downloaded ahead (ADR 0019); mkinitcpio; Limine (ADR 0021);
   the simurvan repository, keyring and package; user, sudo, locale,
   time zone, keyboard, hostname; greetd; snapper; the first snapshot.
   Dual boot is not offered or claimed.
5. **Disk safety**:
   - The USB stick the ISO runs from, and any mounted, swap or
     device-mapper device, are never offered; the target must be a whole
     disk of at least 20 GiB.
   - *Look again* names the disk (path, model, serial, size), lists its
     partitions and their labels and file systems, and says that all of it
     will be erased. Erasing needs the disk's path typed back; nothing is
     written before that.
   - Every step is idempotent or checks its precondition, writes its state
     to the journal on the target, and stops with a clear message on an I/O
     error, a full disk or a lost mount. An interrupted install can be
     started again from the beginning on the same disk; it never leaves a
     half-installed system that looks complete (the final verification
     writes the marker the first boot checks).
6. **Verification before reboot**: the target mounts by name, its fstab and
   Limine config parse and name existing files, the slots are filled,
   the boot and layout checks of `simurvan doctor` pass against the target; only then the *Done* screen offers
   the reboot.

## Consequences
- archinstall leaves the ISO once phase 1B is done; `iso_config_check.py`
  and the archinstall config generator go with it.
- More code of our own on the riskiest path; mitigated by the fake `Exec`
  in unit tests and by end-to-end installs on disposable virtual disks in
  CI (ISO booted through its own EFI loader in OVMF, installed, rebooted
  from the virtual disk through Limine).
- One shared implementation of the layout, boot and repository steps for
  the installer and the running system.

## Rollback
Until phase 1B is done the ISO ships `simurvan-install` as today. After it,
going back is a revert of the ISO profile change; installed systems are not
affected by which installer made them, as long as the layout is the same.
