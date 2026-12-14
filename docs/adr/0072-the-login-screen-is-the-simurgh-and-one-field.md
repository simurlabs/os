# 0072. The login screen is the Simurgh and one field

- Status: proposed (2026-12-09); decisions 4 and 5 amended by [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (the field becomes a progress line; no motes, no light into the theme's base); decisions 2 and 4 amended by [0081](0081-the-password-field-is-a-wing-that-does-not-count.md) on the login screen (a wing of 13 feathers that does not count, one line length, a glint, an ember shedding, a hint); decision 9 amended by [0083](0083-the-boot-screens-passphrase-is-the-wing-that-does-not-count.md) (the boot screen's passphrase field is the login screen's wing, drawn still, to the pixel)
- Date: 2026-12-09
- Amends: [0014](0014-graphical-login.md) (what the login screen shows); the passphrase prompt of [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) decision 1 and [0034](0034-boot-screen-holds-the-prompt.md) (how it is drawn, not where or by whom)

## Context

Saman, 2026-12-08: a login screen as simple as the third-party distro's but far more
beautiful, distinctive and Simurvan's own. The third-party distro's idea, and only its
idea (learn-only, nothing of its code, assets, proportions, fonts or
palette is used): on a dark screen one large brand mark in the centre, and
under it one password field with a lock and an eye that shows the
password. The person is already chosen; the password is all that is typed;
nothing else is on the screen.

The login screen before this (ADR 0014) was Chini's milk glaze with two
drifting lights, the name Simurvan in Libron, the time, an avatar with
the person's initial, their name and a list of people, a pill for the
password, the machine's name and power and restart buttons. Since ADR
0070 the boot screen is the Simurgh alone on Zafaran night, so the screen
went from the bird on the night to a light screen of a different design.

## Decision

1. **The boot screen carries on.** The login screen is Zafaran night
   (#1A1D24) with the boot screen's Simurgh (Saman's artwork, its own
   paths, `shell/greeter/art/simurgh.svg` and `gilt.svg` written by
   `packaging/art/make-boot-art.py` with the boot screen's images, and
   drawn by Qt from the SVG at the screen's own pixels, so it is sharp at
   any size and at scale 2; its halo is drawn at the bird's full size,
   blurred in floating point and dithered, so a large halo shows no
   rings) in the place the boot screen draws it: a third
   of the screen's height, never wider than half its width, a little above
   the middle (`shell/greeter/Zafaran.js`, `layout`). Its halo lit, the
   bird breathes slowly: the halo and a scale of 0.8 % every 4 s, the
   boot screen's breath. Its palette is the boot screen's, not a theme's:
   saffron #D9B66C, gilt #F0D79C, parchment #B4AFA5 for words, and ember
   #D98364 for a wrong password, kept once in `Zafaran.js` and held to the
   other copies by `tests/greeter_test.sh`.
2. **One field, and nothing else.** Under the bird, where the boot screen
   asks for the passphrase: no box, a saffron hairline that grows from its
   centre a step for each character, a small saffron feather for each
   character above it (no dots, no word "Password"), the lock at the
   longest line's left end and the eye at its right. No clock, date,
   machine name, name, avatar, list of people, power or restart button.
3. **Keyboard first.** Return logs in, Tab (or the eye) shows the password
   in gilt and hides it, Esc empties the field, Up and Down choose another
   person on a machine with more than one (their name shows under the line
   for 2.4 s, then nothing). The person is the first with a uid from 1000
   and a login shell, as before. Ctrl+Alt+F2 is a text login, as before;
   to switch the machine off before anyone logs in, its power key
   (logind), or the text login.
4. **The field answers.** Each character sends a glint of gilt across the
   bird, tail to crest, 0.7 s. From Return the field becomes the
   progress line of ADR 0074 (it amends the two motes of light this
   decision first ran along the line while greetd checked). A wrong password is a gentle wing
   shiver (a turn of at most 1.3° about the bird's foot that dies away in
   0.7 s, the wings drawn in by 1.5 %) and the line turning ember until
   the next key; never a shake, and no words. When PAM said something
   (a locked account, the text login a second prompt needs, audit
   SH-M1) those words are shown under the line in parchment.
5. **A good password: the light rises.** (Amended by ADR 0074: the bird is
   held gilt and still, the field is the progress line, and greetd starts
   the session at once; the desktop's cover carries that picture on.) The
   bird turns gilt and rises a
   little, its halo spreads, and the theme's background (Chini's milk
   glaze, the colour the desktop's Hyprland shows first) fades over every
   screen; then greetd starts the session, 0.96 s after the password was
   accepted. The greeter's last frame is that background, never black.
   The greeter's light ends on the colour the desktop's Hyprland paints
   its first frame (ADR 0040 decision 7), so the two frames meet. What
   shows between them, after the greeter's compositor exits and before
   the desktop's draws, is not the greeter's to hold: it is ADR 0041's
   hop `leave` (the greeter's Hyprland closes its last framebuffer instead
   of the kernel removing it, which today turns the screen off for a
   frame, and the VT stays in graphics mode across the greeter session's
   end instead of logind showing the console's night for about 1.5 s; ADR
   0049, points 2 and 4). ADR 0048's measurement of that span (password to
   desktop, every 0.1 s) runs on every ISO E2E and becomes a failing check
   the moment the guest says every hop is built.
6. **Every screen, any size.** Every size follows the bird's, so 1024x768,
   1920x1080 and a 4K screen at scale 2 are one picture (images drawn for
   a 4K screen's third, mipmapped down). On several monitors the bird, the
   field and the keyboard are on the screen at the top left of the layout
   (Hyprland puts the first monitor at 0,0), whatever order Quickshell
   lists the screens in; the others are the night alone.
7. **Cheap to draw, at the screen's rate.** Only images move (opacity,
   position, scale, a rotation of the bird, the glint as three clipped
   windows of the gilt bird), each on Qt's animation clock with eased
   curves: no shader, no blur at run time, no canvas. A key costs one
   small image (a feather added to a list, never the row made again), so
   typing never waits on drawing; a glint a third of the way across goes
   on while the next starts, so fast typing is a stream of light. It draws in Qt's
   software renderer too, which the watchdog (ADR 0036) falls back to.
   The safety net is unchanged: a greeter that draws nothing, or cannot
   start, ends at the text login (ADR 0036, 0050, 0055, 0056).
8. **Reduced motion.** With `SIMURVAN_REDUCED_MOTION=1` (Theme.motion 0)
   nothing breathes, glints or shivers; the face appears at once and a
   good password goes straight to the background.
9. **The passphrase on the boot screen is the same field.** Plymouth's
   theme (`simurvan.script`) draws the lock, the hairline and the feathers
   in the same places (one layout, held by `tests/boot_screen_test.sh`),
   and each character sends the sheen across the bird once; it has no eye
   (Plymouth cannot show the passphrase). `prompt.png` ("Passphrase", in
   Libron) and `bullet.png` are gone, so the boot art needs no font. The
   flow is unchanged: the same password agent, the same order of units,
   the same quit.

## Consequences

- From power-on to the desktop the screen is one design: the bird on the
  night, its field, its light.
- The login screen no longer follows the theme (it never followed the
  person's own theme: no one is logged in), except for the background its
  light spreads into, the system theme's.
- Someone who used the power buttons on the login screen uses the power
  key. The machine's name is in `simurvan doctor` and the text login.
- The ISO E2E tells the login screen from the boot screen by the field's
  eye (`check_splash.login_field`): the boot screen has no field, or the
  lock alone when it asks for a passphrase. `check_greeter.py` and
  `check_handoff.py` (its new kind `greeter`) judge it so.

## Not in this decision

- The frames between the greeter's compositor and the desktop's: ADR
  0041's hop `leave` (a patch to Simurvan's Hyprland and the VT kept in
  graphics mode across the greeter's session), its own decision; and the
  desktop's shell fading in with the bird's light.

- Remembering the last person who logged in on a machine with several.
- A light that spreads into the person's own theme (it needs their theme
  before they are logged in).
- Showing the passphrase on the boot screen.

## Test

- `tests/shell_logic_test.sh`: the layout at six screen sizes and at
  scale 2, the hairline's growth and its end, the feathers' cap, the words
  a failure shows.
- `tests/greeter_test.sh`: the palette's copies agree; the screen is the
  night, the bird and the field and nothing else; the bird on one screen;
  the light ends on the background before greetd launches; Tab; the
  password shown only when asked; reduced motion.
- `tests/boot_screen_test.sh`: the login screen's art is the boot
  screen's, byte for byte, pinned by `boot-art.sha256`; the passphrase
  field is drawn with no word, laid out as the login field, with a glint.
- `tests/pixel_checks_test.sh`: the login screen as Quickshell drew it
  (headless sway, software rendering, 1280x800 and 1024x768) passes
  `check_greeter.py` and is the kind `greeter`; the boot screen, the boot
  screen asking for a passphrase (the eye painted out), the old Chini login
  screen, the desktop, black and the text login are refused.
- `tests/qmp_shots_test.sh`: a watch from the boot screen to the greeter
  of ADR 0072.
- CI: `tests/greeter_shot.sh` in the Arch job (artifact `login-screen`);
  the ISO E2E install, dual-boot and GPU jobs judge the screen QEMU shows.

## Amendment (2026-12-10)

- Saman, 2026-12-10 (delegated decision): the lock and the eye are gone from both the login screen and the boot screen's passphrase prompt; the field is the Simurgh's hairline and its feathers only. Decision 2's "the lock at the longest line's left end and the eye at its right" no longer holds; Tab still shows the password (nothing is drawn for it). Since the two screens are now the same picture, the E2E tells them apart by the guest's `E2E-GREETER-READY` on the serial line (`check_handoff.name_fields`), not by pixels. Tests: `tests/greeter_test.sh`, `tests/boot_screen_test.sh`, `tests/shell_logic_test.sh` (no lock, no eye, nothing to click), `tests/pixel_checks_test.sh`, `tests/qmp_shots_test.sh`.
