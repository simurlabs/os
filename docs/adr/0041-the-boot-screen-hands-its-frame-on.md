# 0041. The boot screen hands its last frame on, to the desktop

- Status: proposed; its proof is in place as a measurement ([0048](0048-the-handoff-proven-before-it-is-built.md)); hops `retain`, `closefb` and `vt_graphics` built, with what the sources showed since ([0049](0049-the-handoffs-first-hops.md)); `adopt`, `leave` and the units' order to come
- Date: 2026-12-04

## Context

ADR 0040 keeps the screen from going black between the boot screen and the
login screen by painting every layer in between the same night. What it
leaves out (its "Not in this decision"): the name does not stay on the
screen through the handoff, and nothing covers the frame from the login
screen to the desktop. Three things on the path each throw the picture
away, read in the sources:

1. **Plymouth removes its framebuffer.** `ply_renderer_buffer_free` calls
   `drmModeRmFB`, and RMFB disables every plane and CRTC that still shows
   the framebuffer. `--retain-splash` keeps the VT, not the picture.
   Linux 6.8 added `DRM_IOCTL_MODE_CLOSEFB` for exactly this case: "similar
   to RMFB, except it doesn't disable planes and CRTCs … useful to
   implement flicker-free transitions between two processes"
   (`include/uapi/drm/drm.h`). Plymouth's upstream `main` does not use it.
2. **greetd puts the VT in text mode** before the greeter (ADR 0040,
   context 1), and the kernel then forces the console over any DRM master.
3. **Hyprland modesets on start.** aquamarine commits its own first frame
   (ADR 0040, context; ADR 0040 decision 7 made that frame the night).
   After the password, the greeter's Hyprland exits and logind returns the
   VT to text mode before the session's Hyprland starts: the console shows
   again, now between the login screen and the desktop.

The third-party distro reached a seamless path from the drive unlock to the desktop by
replacing Plymouth with its own splash (sway and Quickshell in the
initramfs), holding the DRM devices open across the stop, a greetd setting
that leaves the VT in graphics mode, and an aquamarine that adopts a lit
display without a modeset (its boot-splash documentation). Its
own limit: from the login screen to the desktop the console still shows.
Its splash makes the initramfs about 135 MiB uncompressed (its own figure).

## Decision (proposed)

Keep Plymouth (ADR 0023, ADR 0034: the passphrase on the boot screen) and
carry its last frame through every hop to the desktop, each hop measured.

1. **Plymouth closes, not removes, its last framebuffer** on
   `quit --retain-splash`: a patch in Simurvan's Plymouth package (as ADR
   0038 builds Hyprland) uses `DRM_IOCTL_MODE_CLOSEFB` when the kernel has
   it, and falls back to RMFB otherwise (older kernels unchanged).
2. **The VT stays in graphics mode to the greeter.** A small patch to
   greetd adds a `[terminal]` setting that skips `KDSETMODE KD_TEXT` for the
   greeter and the session; the text login and the emergency shell reset
   the VT themselves (`TTYReset=yes`). ADR 0040's night stays as the
   fallback whenever any hop is missing.
3. **Hyprland adopts a lit display.** A patch to aquamarine, with an
   environment variable the greeter and the session set only while a held
   frame exists, takes the current mode and framebuffer of a CRTC that is
   already on in the mode it wants, and commits its first frame only when
   the greeter's (or the startup cover's) layer is opaque, 5 s at most.
4. **From the login screen to the desktop**, the greeter's Hyprland
   leaves its last frame with CLOSEFB-equivalent semantics and the
   session's Hyprland adopts it as in 3: the console never shows. This is
   the step the third-party distro has not done.
5. **NVIDIA and other drivers without the pieces** keep ADR 0040's night
   path; nothing here is required to boot.

## Measured (to fill in)

The proof is the screen, as in ADR 0040: QEMU's screen every 0.1 s on
boot 1 of the install and dual-boot jobs, now judged strictly: after the
boot screen, every screen up to the desktop is the boot screen, the login
screen or the desktop, never the console's night or black; and the same
from the password to the desktop. Each GPU in the CI matrix (std,
virtio-vga, virtio-gpu, qxl, vmware-svga, bochs) reports which hops held.

## Consequences

- Three more patched packages to carry (Plymouth, greetd, aquamarine), each
  small, each with a fallback to upstream behaviour, each to be offered
  upstream.
- A closed framebuffer can be read by the next DRM master; the frame is the
  boot screen, which holds no secret (the passphrase field shows dots).

## Not in this decision

- Replacing Plymouth (the third-party distro's way): weighed and set aside for now: a much
  larger initramfs and a second unlock UI to maintain.
