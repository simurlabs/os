# 0023. Dual boot, installing into free space, and how Simurvan looks at boot

- Status: accepted (2026-11-30, Saman); its consequence on the other system's clock amended by [0062](0062-the-hardware-clock-follows-the-other-system.md) (beside a system that keeps local time the hardware clock keeps local time); decision 1's typed disk path superseded by [0069](0069-the-summary-replaces-the-typed-disk-path.md)
- Date: 2026-11-30
- Amends: [0021](0021-limine-bootloader.md) (the config gains other systems and a look), [0022](0022-native-installer.md) (decision 4: whole disk only; decision 3: the *You* screen)

## Context
Saman asked (2026-11-30) for, in his words: Simurvan's name shown in a
beautiful way while the machine boots; an installer that finds the disks by
itself and has a *free space* choice that finds the empty space to install
into; dual boot, which he wants for this system without exception; a step
that asks for the person's name, user name and password; a beautiful,
unique animation of Simurvan's name after the install; and an install that
is easy, fast and free of errors.

What exists (read from the code at 35184de):
- The installer (ADR 0022) erases a whole disk: `wipefs`, `sgdisk
  --zap-all`, a 1 GiB ESP and btrfs on the rest. Only a whole disk of at
  least 20 GiB with nothing mounted is offered. Dual boot is "not offered or
  claimed" (ADR 0022 decision 4, docs/ISO.md).
- The Limine config (ADR 0021 decision 3) lists only Simurvan's entries,
  `timeout: 0` and no other option: no menu is ever drawn and nothing of
  Simurvan is on the screen until the login screen.
- *You* asks user name, password twice, computer name, time zone and
  keyboard; there is no field for the person's own name.
- The kernel command line is quiet (ADR 0014); the screen is black from
  Limine to the greeter.

From Limine 12.11.1's `CONFIG.md` (the pinned version, read 2026-11-30):
the `efi` protocol chainloads an EFI application by path, and a path can
name another partition with `guid(<partition GUID>):/...`; the global
options `interface_branding`, `interface_branding_colour`,
`interface_help_hidden`, `wallpaper`, `wallpaper_style`, `backdrop`,
`term_foreground`, `term_background`, `term_palette`, `terse` and `quiet`
draw the menu; with `timeout: 0` the menu is skipped entirely.

## Decision
1. **Two ways to install, both offered on *Where*:**
   - *Erase the whole disk* (today's plan, unchanged).
   - *Install next to what is there* into **free space**: an unpartitioned
     gap of at least 20 GiB on a GPT disk. The installer finds every such
     gap itself (`sfdisk --json`, sectors aligned to 1 MiB) and offers the
     largest; it creates two partitions inside the gap only (a 1 GiB ESP of
     Simurvan's own and btrfs on the rest) and never writes outside it:
     no `wipefs`, no `--zap-all`, no change to an existing partition, no
     partition moved or resized. Confirming still needs the disk's path
     typed back, and *Look again* lists every existing partition as
     **kept**.
   - Making room (shrinking the other system) stays with the other system's own
     tools: resizing NTFS, BitLocker or another system's partitions is not
     done and not offered. A disk with an MBR table, or a gap under 20 GiB,
     is shown with the reason it cannot be used for this.
2. **Simurvan's own ESP, always.** The other system's ESP (often 100 MiB) cannot hold
   Simurvan's kernels and two fallback slots (ADR 0021). Simurvan never
   writes to another system's ESP; its own 1 GiB ESP (type EF00) holds
   Limine, the config, the kernels and the slots exactly as in ADR 0021,
   so every update, trial boot and doctor check is the same code in both
   ways of installing. UEFI allows several ESPs; the firmware boot entry
   points at Simurvan's.
3. **Other systems in Limine's menu.** At install and whenever the config
   is written, Simurvan looks for other systems on every ESP of the
   machine (mounted read-only): Microsoft's boot manager (`/EFI/Microsoft/Boot/bootmgfw.efi`)
   and other EFI loaders (`/EFI/<name>/shimx64.efi`, `grubx64.efi`,
   `systemd-bootx64.efi`; never `BOOT` or `simurvan`). Each becomes an
   `efi` entry after Simurvan's own, its path on its own partition
   (`guid(<PARTUUID>):/EFI/...`). Simurvan's entries stay first and stay
   the default (`LoaderEntryDefault`, the trial boot and recovery of ADR
   0021 are unchanged). With another system present the menu waits
   **5 seconds**; with none, `timeout: 0` as before.
4. **Simurvan's look in Limine.** The config always carries Simurvan's
   look: the branding *Simurvan* in cobalt (the menu's small header line;
   it stays as written so configs written since #50 stay valid), the help line hidden, the Chini
   colours for the text, a wallpaper of Simurvan's name in Libron, set in
   spaced capitals as **SIMURVAN** (amended 2026-11-30 at Saman's request)
   (`/limine/simurvan.png`, centered on the milk-glaze backdrop) and
   `terse: yes`. The config's validator accepts exactly these options and
   checks the wallpaper exists.
5. **Simurvan's name while booting:** a Plymouth theme of our own
   (`simurvan`), Simurvan's name in Libron, the same spaced capitals
   **SIMURVAN** as the wallpaper, with a slow turquoise light
   moving through it, from the initramfs until the login screen takes the
   screen (`splash` on the kernel command line, the `plymouth` hook in
   mkinitcpio, the greeter started after `plymouth-quit-wait.service`).
   The trial boot keeps it; a failure shows the console as before
   (Plymouth gives the screen back on any boot failure).
6. ***You* asks the person's name first**, then the user name (suggested
   from the name, editable), the password twice, the computer name, time
   zone and keyboard. The name goes into the user's GECOS field, shown by
   the login screen. All fields are checked as they are typed.
7. **After the install, the name moves**: *Done* plays a short animation
   of Simurvan's name (drawn in the terminal, a few seconds, any key skips
   it) before offering the reboot; it never delays an unattended install.
8. **Errors**: each failure ends on one screen that says what happened, in
   words, what was and was not changed on the disk, and the one thing to do
   next; the full log is kept on the live system. A free-space install that
   fails leaves the other partitions untouched by construction (decision 1)
   and its own two partitions are reused by a re-run (found by their
   partition names, `Simurvan EFI` and `Simurvan`, inside the same gap).

## Consequences
- Dual boot is supported and claimed for UEFI GPT machines with Microsoft's
  boot manager or another EFI system, installed into free space; docs/ISO.md says so.
- An update of the other system that moves its boot manager first in the
  firmware order makes that system boot by default; Simurvan stays reachable from the
  firmware's boot menu and `simurvan doctor` reports the order. That system's
  clock in local time is not changed by the installer.
- The end-to-end tests gain a dual-boot run: a disk prepared with a
  dual-boot layout (ESP with `bootmgfw.efi`, MSR, NTFS) and free space;
  the install goes into the free space; the other partitions are
  byte-identical before and after; Limine's menu lists the boot manager; booting
  it (one-shot) reaches the stand-in loader.
- More config options for Limine: each one is in the pinned version's
  `CONFIG.md`, and the validator refuses anything else, as before.

## Rollback
Each part is its own change: the free-space plan, the other-system entries,
the look and the Plymouth theme can be reverted one by one. Installed
systems keep working with a config without them (`simurvan boot config`
rewrites it).
