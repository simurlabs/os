# 0183. The emulated card's mode set is not a flash between the night and the login screen

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Amends [0180](0180-from-the-firmwares-logo-straight-to-the-login-screen.md)
  (what `check_handoff.py --nosplash` lets stand between the kernel's night
  and the login screen). Its body is not edited; its boot path, its
  fallbacks (Plymouth for an encrypted root's passphrase, the console's
  ask when Plymouth is not running) and every other judge are unchanged.

## Context

After ADR 0180, "Install from the ISO and test the installed system" failed
now and then at boot 1: *NOT straight to the login screen: between the
night and the login screen: other x1*. Main's ISO E2E run 49676334585
(0f03f344, job 153027154343) at 3.239 s and PR #266's run 49677648975
(job 153022351334) at 3.944 s; the same job passed on #264's, #265's and
#266's final heads.

Both `other` frames are the same picture, pixel for pixel: 1280x800 of
vertical stripes, four colours two pixels wide each, eight pixels a
period: rgb(32, 32, 0), rgb(0, 224, 64), rgb(0, 192, 128), black. That is
the console's night, rgb(26, 29, 36), as it lies in video memory
(XRGB8888: bytes `24 1d 1a 00`), each byte drawn as one doubled pixel
through OVMF's RGB332 palette (`0x24` is rgb(32, 32, 0), `0x1d`
rgb(0, 224, 64), `0x1a` rgb(0, 192, 128), `0x00` black). The screen before
and after it is the night.

That is what QEMU's standard VGA shows while its driver sets a mode:
bochs-drm (`bochs_hw_setmode`) writes VBE's `ENABLE` 0 first, then the
mode, then `ENABLE` again. With VBE off, QEMU's `vga.c` draws the legacy
VGA path, whose registers it left at 256 colours with pixel doubling when
VBE was enabled, through the DAC palette OVMF's QemuVideoDxe set. Video
memory holds the night the console painted on simpledrm before bochs-drm
took the card (fbcon=nodefer, ADR 0180's `vt.default_*`). The frame watch
(`qmp_shots.py`, a QMP screendump every 0.1 s) sees it only when a
screendump lands between two of the vCPU's port writes: a few times in
several runs. It is not Simurvan's boot path, not Hyprland's start-up zoom
(Hyprland starts about 6 s later; #265's patch does not touch it) and no
real GPU has it: it is the emulated card. ADR 0070 met the same mode set
on the live root (its memory cleared, a torn black frame).

## Decision

1. `check_handoff.py` sorts this screen as its own kind, `modeset`: every
   pixel of nine rows across the screen is the night's four bytes through
   the RGB332 palette, each doubled, at one phase per row. Any other
   picture, the same stripes from any other colour included, is sorted as
   before.
2. `--nosplash` (ADR 0180) lets `modeset` stand between the kernel's night
   and the login screen, as it lets black (the same mode set clearing the
   memory). It is not the kernel's night: a boot whose first quiet screen
   is `modeset` still has never shown the night. No other judge takes it.

## Consequences

- The ISO E2E's boot 1 no longer fails on the emulated card's mode set;
  any other frame between the night and the login screen still fails it.
- Tests: `tests/pixel_checks_test.sh` (main's real frame,
  `tests/fixtures/shots/night-vbe-off.png`, is `modeset`; the night's bytes
  made here are, another colour's are not), `tests/qmp_shots_test.sh`
  (`--nosplash` passes the night, `modeset`, the night; a `modeset` with no
  night before it fails).
