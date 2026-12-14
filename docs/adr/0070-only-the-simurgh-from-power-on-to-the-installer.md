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

The third-party distro (learn-only, nothing copied) shows a static logo and a timer-driven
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

## Amendment (2026-12-09): the Simurgh from first light to the installer at every size

The boot frames of the ISO E2E (artifact 16222437395) showed the live
ISO's screen still left the Simurgh: flat night, a black frame, flat night
again. What was found and changed, in place of the consequence above that
set `UseSimpledrm=1`:

- The live initramfs has no GPU driver (ADR 0035): its Plymouth is told to
  draw on simpledrm at once and at any size (`UseSimpledrm=2` in the live
  `plymouthd.conf`). Without it Plymouth waits its 8 s `DeviceTimeout` and
  the bird only shows after switch-root, briefly on a quick boot
  (2026-12-09, ISO E2E run 48151762909); with `UseSimpledrm=1` its DRM
  renderer still skips a simpledrm screen of 640x480, 800x600 or 1024x768
  until that timeout ("better to wait for the native driver"), so at
  1024x768 the screen was flat night from 4 to 11 s and the bird rose at
  12 s (boot frames, artifact 16222437395). `2` opens it with force, as
  `nomodeset` does.
- The live main entries leave fbcon's take-over deferred (no
  `fbcon=nodefer`; amends ADR 0026's "every entry has it", which the speech
  entries keep). Bound early, fbcon took the GPU driver's new framebuffer
  the moment the driver replaced simpledrm and mode-set it while no DRM
  master held the new card: a black frame until Plymouth reopened the
  screen on it (11 s in the same frames). Deferred, nothing mode-sets the
  driver's card before Plymouth does: the last frame stays on the screen
  for the moment Plymouth needs. The console is bound when the screen is
  handed over (one write to tty1, `boot-screen handover`); getty no longer
  resets or hangs up tty1 on the live ISO, so the vconsole setup that
  binding reruns meets no hangup (the EIO of ADR 0029's first fact).
- On a splash boot of the live ISO Plymouth is not quit when the boot
  ends: `plymouth-quit.service` and `plymouth-quit-wait.service` are
  skipped (`ConditionKernelCommandLine=!splash`), getty logs root in under
  the Simurgh, and the installer hands the screen over right before its
  first frame (`/usr/local/lib/simurvan/boot-screen handover`: the
  console's night, Plymouth quit, the console bound, the console font).
  Before, the screen was the console's flat night for about five seconds
  between the bird and the installer (13 to 18 s at 1920x1080).
  `simurvan-boot-screen.service` hands it to the console if nothing has
  within 120 s; a script= boot or another console hands it over at login.
- The Simurgh is drawn from the SVG at the height it has on each common
  screen (0.34 of 480 to 2880 pixels, twenty sizes, palette PNGs, about
  0.6 MB in the initramfs): such a screen shows it at exactly its own
  pixels, any other shrinks the next larger one by a few pixels; before,
  one 720-pixel bitmap was resampled bilinearly at boot. The live
  `plymouthd.conf` sets `DeviceScale=1`, so a HiDPI screen is laid out in
  its own pixels too. The animation runs at 60 frames a second, stepped by
  frame and held to Plymouth's clock (which comes 30 times a second); the
  rise and the sheen ease with smootherstep; the halo's fall-off is
  dithered. The installed system's `plymouthd.conf` keeps Plymouth's own
  device scale for now (its passphrase prompt is drawn at one size).
- `tests/e2e/bootframes-x86_64.sh` takes ten frames a second at 1024x768,
  1920x1080 and 2560x1600 and fails when the Simurgh first shows later
  than 10 s after power-on, when any frame after it is black, or when
  anything but the Simurgh shows before the installer's first frame other
  than the handover's own night (1.5 s at most).

### Note (2026-12-09): the GPU driver's arrival and the watch's own cost

ISO E2E run 48280607667, with the amendment above, still failed its boot
frames. Two causes, neither the art:

- On QEMU's standard VGA the live root's `bochs` replaced simpledrm under
  the Simurgh: the bird froze for one to two seconds while Plymouth waited
  for the new card, and the driver's first mode set cleared the video
  memory before it copied Plymouth's frame back, top down (`bochs` enables
  the mode without `VBE_DISPI_NOCLEARMEM`, and QEMU's `vga.c` zeroes the
  screen then): a torn, mostly black frame at 23 s at 2560x1600. The live
  initramfs now loads `bochs` before its hooks (`MODULES=(bochs)` in
  `archiso.conf`; no firmware, a few dozen KiB, an exception to ADR 0035
  for this one driver), so Plymouth, whose hook runs after udev's, opens
  its card from the first frame and nothing changes cards while the
  Simurgh shows. Real GPUs still get their driver from the live root;
  simpledrm (`UseSimpledrm=2`) carries the Simurgh there until it comes.
- The frame watch slowed the boot it timed. QEMU writes a PNG screendump
  in its main thread with the big lock held; at ten a second that was
  most of the main loop at 2560x1600 (four screens a second came, six at
  1920x1080, seven and a half at 1024x768), every disk read and port write
  of the guest waited on it, and the firmware's screen held until 7.3,
  9.1 and 12 s. `bootframes-x86_64.sh` now takes its screens as PPM
  through the handoff watch (`check_handoff.py`), times each one when it
  is asked for, keeps a PNG only where the kind changes, and is judged by
  `check_handoff.py --boot` with the same limits (10 s, 1.5 s), and one
  more: no two screens from first light to the installer more than
  0.75 s apart.

## Amendment (2026-12-09): no black frame at the handover

ISO E2E runs 48300568058 (1024x768 and 2560x1600), 48304374131 and
48310501062 (1920x1080) each showed one fully black screen, rgb(0, 0, 0),
between the Simurgh and the night when the installer took the screen;
other runs of the same live ISO passed. Not the size: a window present at
every handover that a screen ten times a second catches or misses.

- **Cause.** `boot-screen handover` quit Plymouth plainly. Upstream's
  plain quit drops DRM master and puts tty1 in text mode (`hide_splash`,
  src/main.c), then frees its heads, removing the framebuffer it shows
  (`drmModeRmFB`, src/plugins/renderers/drm/plugin.c). The kernel turns
  the plane and the CRTC off when the framebuffer on the screen is
  removed (`drm_framebuffer_remove`), and the screen is black until the
  console's framebuffer is put back with a full mode set (on QEMU's
  standard VGA the mode set clears the video memory first, the note
  above). The window closes only if fbcon, bound and in its text-mode
  switch, put the console's framebuffer on the screen before Plymouth
  removed its own (`FB_ACTIVATE_KD_TEXT`): an order the handover hoped for
  (a bounded wait for fbcon's bind) and never held.
- **Decision.** The handover quits Plymouth with `--retain-splash`, as the
  installed system has since ADR 0049: Simurvan's Plymouth closes its
  framebuffer (`DRM_IOCTL_MODE_CLOSEFB`) instead of removing it, so the
  CRTC never goes off, and when plymouthd exits the kernel puts the
  console's night-painted framebuffer on the screen at the same mode in
  one step. A retaining Plymouth leaves tty1 in graphics mode, its
  keyboard off and its settings raw and locked;
  `/usr/local/lib/simurvan/console-text` (Python, on the live system for
  archinstall already; `iso/build.sh` lists `python` and refuses a live
  system without `python3`) undoes these three as Plymouth's plain quit
  does, text mode last, so fbcon shows the installer over the night
  already on the screen. The order: night painted, console bound, quit
  retaining, text mode, font. No step of it depends on when fbcon binds or
  when a screen is taken. `iso/build.sh` refuses a live system whose
  handover quits plainly or lacks `console-text`.
- **Tests.** `tests/boot_screen_test.sh` runs the handover against a
  stand-in kernel that keeps what the screen shows (Plymouth's frame, the
  console's framebuffer, unpainted or night, or nothing with the CRTC off)
  and a stand-in Plymouth whose plain quit removes its framebuffer: the
  screen must go Simurgh then night, never black, with fbcon bound in time
  and with fbcon never bound (the old handover fails the second);
  `console-text` is run on a raw pseudo-terminal.
- **Not shown without a VM** and left to the ISO E2E's boot frames: the
  frames themselves, and that fbcon shows the installer after
  `console-text`'s text mode on real hardware's GPU drivers. A kernel
  without CLOSEFB (older than 6.8) or an upstream Plymouth (aarch64)
  removes the framebuffer on exit as before: no worse than the plain quit.

## Amendment (2026-12-09, later): the live ISO's Plymouth is Arch's

The amendment above rested on Simurvan's Plymouth, and the live ISO does
not have it: the live root installs `plymouth` from the snapshot's `extra`
(releng's `pacman.conf`; `iso/build.sh` adds the name to
`packages.x86_64`), and Simurvan's CLOSEFB build (`packaging/plymouth`,
26.134.222-3.2) goes only into `airootfs/usr/local/share/simurvan/pkgs`, the
installed system's packages. Upstream's `quit --retain-splash` closes
nothing: plymouthd exits and the kernel removes its framebuffers
(`drm_fb_release`), the one on the screen with them, so the black frame was
certain, not a race. PR #170's ISO E2E (jobs 148358306665, 148361157633)
saw it at every size: Simurgh, black for 0.12 to 0.2 s (21.4 s at
1024x768, 22.8 s at 1920x1080, 23.1 s at 2560x1600), then the night.

- **Decision** (Saman's order, from his VM runs with the ISO's own kernel).
  Plymouth's framebuffer leaves the screen before Plymouth quits: night
  painted, console bound, `plymouth deactivate` (Plymouth stops drawing and
  drops DRM master; its frame stays), `console-text` (tty1 unlocked,
  canonical, keyboard on, text mode, then `/dev/fb0` set again with
  `FB_ACTIVATE_FORCE`, which with no DRM master puts the console's
  framebuffer on the screen whether fbcon is bound or not: one blocking
  commit, same mode, no CRTC off), a poll of debugfs until no plane shows
  a framebuffer of `plymouthd` (5 ms steps, at most 0.25 s, no wait when it
  is already gone), then `quit --retain-splash` (a plain quit of a
  deactivated Plymouth would dump its details onto the console), then the
  font. No fixed sleep is added: the handover costs one Plymouth round
  trip and one Python start more than before. `iso/build.sh` refuses a
  live system without the deactivate or without `console-text`'s
  framebuffer step.
- **Tests.** `tests/boot_screen_test.sh`'s stand-in Plymouth is now the
  live ISO's (upstream: every quit removes its framebuffers), with a
  stand-in debugfs; the handover must go Simurgh then night with fbcon
  bound, never bound and late, and the first handover of this pull request
  is shown black against it (10 checks fail on it).
- **Not shown without a VM**: the frames (ISO E2E boot frames), and that
  real GPU drivers' fbdev emulation takes `FB_ACTIVATE_FORCE` as
  `drm_fb_helper_set_par` does on bochs.
