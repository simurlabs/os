# 0180. From the firmware's logo straight to the login screen

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Amends [0023](0023-dual-boot-free-space-and-boot-look.md) decision 5 (the
  boot screen in every installed system's initramfs),
  [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) and
  [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) for the
  installed system (the live ISO keeps its boot screen),
  [0040](0040-one-night-from-boot-screen-to-login.md) and
  [0041](0041-the-boot-screen-hands-its-frame-on.md) for a boot without a
  boot screen, and [0076](0076-the-greeter-adopts-the-boot-screens-frame.md)
  (there is no frame to adopt then). Their bodies are not edited.

## Context

Saman (2026-12-15): after the UEFI firmware's logo the machine should go
straight to the login screen, with no Plymouth Simurgh first, and power-on
to the password field should be as fast as it can be. On an installed
system the boot screen was the Simurgh rising and living for the 3 to 5 s
the boot takes, then the login screen drew the same bird in the same place.
It was beautiful, but it was a second picture of the same thing before the
one that matters, and it cost time: Plymouth in the initramfs (its images
and DRM renderer unpacked first), `plymouth-quit` and `plymouth-quit-wait`
between `systemd-user-sessions` and greetd (0.24 s on the CI VM, main's ISO
E2E run 49580265729, later boots: login screen 7.07 to 7.61 s after the
kernel started).

The one thing the boot screen must do before the login screen is ask an
encrypted root's passphrase (ADR 0024): that ask is in Plymouth's field,
the login screen's own (ADR 0072, 0179).

## Decision

1. **No boot screen when nothing is asked.** An install with no encrypted
   root writes no `plymouth` hook into the initramfs and boots with
   `plymouth.enable=0` and no `splash`. Plymouth's start and password units
   skip themselves on it, in the initramfs and after it
   (`ConditionKernelCommandLine=!plymouth.enable=0`, Plymouth's own); its
   quit units carry no such condition, so Simurvan's drop-ins
   (`simurvan-no-boot-screen.conf`) add it, and greetd, ordered after them,
   waits on none. The screen shows the firmware's logo, then the kernel's
   console with nothing on it, Zafaran night (`fbcon=nodefer`, colour 0,
   no cursor; ADR 0040), then the login screen rising out of that night.
2. **Plymouth only for a passphrase.** An encrypted root keeps the hook and
   `splash`; `plymouthd.conf` says `ShowDelay=30`, and plymouthd cancels a
   pending delay when a password is asked, so the first thing drawn is the
   passphrase field under the still bird (ADR 0179 decision 5). Once it is
   answered the bird stays still until greetd's login screen draws it in
   the same place. A boot that asks nothing and is still going after 30 s
   shows the bird. `plymouthd.conf` is written on every install, so a root
   encrypted later finds it.
3. **No text, ever.** Both command lines say `quiet loglevel=3
   udev.log_level=3 systemd.show_status=false vt.global_cursor_default=0`
   (the plain names apply in the initramfs too): no status line of a slow
   start on the night. Emergency mode, a failed root and a passphrase asked
   without Plymouth still speak.
4. **The fallbacks are unchanged, and the passphrase is always asked.**
   Stability comes first (Saman, 2026-12-16). A login screen that cannot
   start (`OnFailure=simurvan-text-login.service`, and the login watch's
   90 s), a machine without a GPU (software rendering) and the display
   fallback come after greetd as before; nothing of theirs waited on
   Plymouth except through ordering, which a skipped unit satisfies at
   once, and a system without Plymouth installed at all leaves the drop-ins
   on units that do not exist, which systemd ignores. An encrypted root's
   passphrase never depends on the boot screen being drawn: the initramfs
   keeps `keyboard` and `sd-vconsole` before `sd-encrypt` (a USB keyboard
   and the keymap at the ask), and mkinitcpio's `systemd` hook carries
   `systemd-ask-password-console`, which asks on the console whenever
   Plymouth is not running (`ConditionPathExists=!/run/plymouth/pid`):
   with Plymouth broken, without a display it can draw on (plymouthd hands
   the ask back to its client), or on a root encrypted after the install
   whose command line still says `plymouth.enable=0`. `tries=0` asks
   again for as long as it takes.
5. **Machines already installed are not moved.** An update never rebuilds
   an installed system's initramfs without the hook or rewrites its Limine
   entries' command lines for this; `simurvan-system::state` is not
   touched. Machines installed before this change keep the boot screen
   they have, which still works; a machine gets the fast path by being
   installed again. A fresh install gets it from the start.

## Consequences

- From the firmware to the login screen there is no second Simurgh, and
  greetd starts right after `systemd-user-sessions`. What the change buys
  is measured by the login bench (`bench-x86_64.sh`, before and after on
  the same runner), not claimed here.
- ADR 0041's handoff of the boot screen's frame (`retain`, `closefb`,
  `splash-hold`, `adopt`) is the encrypted root's path only; on a boot
  without a boot screen `simurvan-splash-hold` skips itself
  (`plymouth --ping` fails) and the night before the login screen is the
  console's, not a held frame.
- The live ISO is unchanged: its boot screen covers a longer start and is
  checked by its own judges (ADR 0070, 0151).

## Tests

`steps.rs`: `the_boot_screen_is_only_for_a_passphrase`, and the install
tests' expectations (no hook and `plymouth.enable=0` without encryption,
the hook and `splash` with it, `ShowDelay=30`). ISO E2E (unencrypted):
`iso-guest.sh` checks the command line, no Plymouth in the initramfs or
running, the quit units skipped; `journal-lib.sh`'s
`e2e_boot_screen_quit` reads a skipped quit as the verdict on such a boot;
`iso-x86_64.sh` judges boot 1 with `check_handoff.py --nosplash` (after the
firmware's screens only the night or black until the login screen rises,
never the boot screen or a console with text) and its password-to-desktop
span with `--held-from-login`. The dual-boot run (encrypted) keeps ADR
0040's and 0041's judges of the passphrase's boot screen, and `dual-guest.sh`
requires Simurvan's Plymouth, theme and renderer (CLOSEFB) in its
initramfs, `splash` and never `plymouth.enable=0`. Unit tests in
`tests/qmp_shots_test.sh`, `tests/handoff_test.sh`,
`tests/e2e_journal_test.sh`; main's own boot 1 watch fails `--nosplash`.
