# 0070. Only the Simurgh from power-on to the installer, and nothing of Arch

- Status: accepted (2026-12-08, Saman)
- Date: 2026-12-08
- Amends: decision 5 of [0023](0023-dual-boot-free-space-and-boot-look.md) (the boot screen shows the Simurgh, not the name); the night of [0040](0040-one-night-from-boot-screen-to-login.md) (Zafaran night, rgb(26, 29, 36), in place of rgb(10, 16, 39)); decision 3 of [0026](0026-iso-boot-look.md) (the ISO's main entries also hide the cursor and keep status lines for failures only)

## Context

Saman, 2026-12-08: from power-on to the installer the screen shows only
the Simurgh, centred, calm, then the installer, with no text and no
cursor; no Arch logo or name from power-on to the installer, nor on the
installed system's boot. Licence attribution that is never shown at boot
(`ID_LIKE=arch`, "based on Arch Linux" in the docs) stays. The ISO must
boot from a Ventoy stick holding several ISOs; Ventoy's own menu is
Ventoy's and outside Simurvan's control.

What a user saw before this:

- The boot screen drew the tracked SIMURVAN name and a thread on a blue
  gradient (ADR 0023 decision 5).
- The console's black, the framebuffer painted when Plymouth quits and the
  greeter's first frame were ADR 0040's night, rgb(10, 16, 39), not the
  installer's Zafaran night (#1A1D24, the installer's console slot 0).
- On the ISO, between the boot screen and the installer: a blinking
  cursor, and on the BIOS and UEFI main entries no `systemd.show_status`
  setting; the console after Plymouth was not painted, so a black frame.
- Alt+F2 on the live ISO printed `Simurvan 7.3.6-arch1-1 (tty2)`; releng's
  `Installation_guide` (which opens Arch's wiki) was on the live system.
- An installed machine's `/etc/os-release` and `/etc/issue` were Arch's
  filesystem package's: "Welcome to Arch Linux!" when systemd shows its
  status (a failed or slow unit), the same name in Plymouth's details view
  and the initramfs' `initrd-release`, and `Arch Linux 7.3.6-arch1-1 (tty2)`
  on the other consoles.
- Simurvan's Plymouth build kept Arch's `-D logo=` (the Arch logo) for
  Plymouth's own themes and installed Arch's logo as the spinner theme's
  watermark: shown only if the theme were changed, but on the machine.

Omarchy (learn-only, nothing copied) shows a static logo and a timer-driven
progress bar on its installed system and no splash at all on its ISO, and
silences failures (`loglevel=0`, `systemd.show_status=false`).

## Decision

1. **The boot screen is the Simurgh alone** (system/usr/share/simurvan/boot/plymouth/simurvan.script):
   Saman's bird (docs/assets/simurgh/simurgh.svg) at a third of the screen's
   height, never wider than half its width, a little above the centre, on
   one flat Zafaran night. No name, no bar, no text. A 0.4 s dark beat,
   then saffron (#D9B66C) light rises through the bird from tail to crest in
   2.6 s with a feathered front and a gilt (#F0D79C) light behind it; after
   that, for as long as the boot takes, a sheen crosses it every 4.8 s,
   seven motes of light drift up from it and its halo breathes every 4 s.
   When Plymouth quits, the last frame (the one `--retain-splash` leaves,
   ADR 0049) is the whole bird, still. The layout follows the screen when
   the firmware's framebuffer is replaced by the driver's.
2. **The animation runs on Plymouth's clock, never on its progress.**
   Plymouth's progress has no history on a live ISO and stalls near a
   quarter (ply-progress.c), so a fill tied to it stops part-way. The rise
   is the bird waking and claims nothing about the boot.
3. **The art is drawn, not shipped by hand:** packaging/art/make-boot-art.py
   draws the PNGs from the SVG with rsvg-convert and Pillow, and
   packaging/art/boot-art.sha256 pins them; tests/boot_screen_test.sh
   holds the committed images to it. The art is not under the GPL:
   docs/assets/simurgh/LICENSE (byte-identical to the installer's, ADR
   0069), with the same file beside the theme.
4. **One night, Zafaran night rgb(26, 29, 36)**: the boot screen, the
   console's colour 0 (`vt.default_red=26 vt.default_grn=29
   vt.default_blu=36` on the installed system's and the ISO's main
   entries), console-night's paint when Plymouth quits (now also on the
   live ISO), and the greeter's first frame. `simurvan update` moves an
   installed machine's ADR 0040 values (Simurvan's own, `RETIRED_PARAMS`)
   to the new ones and still keeps an admin's own values.
5. **The ISO's main entries are quiet to the installer:** `quiet splash
   loglevel=3 udev.log_level=3 systemd.show_status=auto
   vt.global_cursor_default=0` and the night, on UEFI (Limine and the GRUB
   config Ventoy's grub2 mode reads, both made from the systemd-boot entry)
   and BIOS. Failures still show (`loglevel=3`, `show_status=auto`, Esc for
   Plymouth's details, the console given back on failure). The shell after
   leaving the installer gets its cursor back. The speech entry is
   unchanged: text and cursor for the screen reader.
6. **No Arch name on what the boot shows.** The live and the installed
   `/etc/issue` is `Simurvan (\l)`, without the kernel's release. The
   installed `/etc/os-release` is Simurvan's (`ID=simurvan`,
   `ID_LIKE=arch`), written by the simurvan package's
   `40-simurvan-identity.hook` whenever `filesystem` or the hook's script
   is installed or upgraded, before mkinitcpio's hook copies it into an
   initramfs. `simurvan doctor` and the alpha installer's preflight accept
   `ID=simurvan` with `ID_LIKE=arch`. releng's `Installation_guide` is not
   on the live system. Simurvan's Plymouth (pkgrel 3.2) is built with the
   Simurgh as its logo and without Arch's spinner watermark.
7. **Outside Simurvan's control, said so:** Ventoy's menu (it lists the
   ISO's file name in Ventoy's theme), the firmware's own logo, and
   ISOLINUX's one-line banner on BIOS before it reads any config. The
   archiso directory `/arch` and its `archisobasedir=` parameter stay: they
   are never shown while the ISO starts (ADR 0026 decision 6).

## Consequences

- The boot screen, the console and the greeter's first frame are one
  colour, the installer's.
- Tools that look for `ID=arch` on an installed machine now see
  `ID=simurvan` with `ID_LIKE=arch`, as on every Arch-based system; pacman
  keeps the filesystem package's own `/usr/lib/os-release` and leaves its
  new `/etc/issue` as `issue.pacnew`.
- The theme's files are about 105 KB more than the name's; Plymouth's package
  no longer runs rsvg-convert on Arch's logo.
- The live initramfs has no GPU driver (ADR 0035): its Plymouth is told to
  draw on simpledrm at once (`UseSimpledrm=1` in the live
  `plymouthd.conf`), or it waits its 8 s `DeviceTimeout` and the bird only
  shows after switch-root, briefly on a quick boot (2026-12-09, ISO E2E run
  48151762909).
- Not shown in a VM is how the theme looks on real hardware's firmware
  framebuffers; the ISO E2E's boot frames are taken in QEMU only.
