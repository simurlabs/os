# 0179. The password field is a calm row of dots

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Supersedes the wing of [0081](0081-the-password-field-is-a-wing-that-does-not-count.md)
  and of [0083](0083-the-boot-screens-passphrase-is-the-wing-that-does-not-count.md)
  (the boot screen's passphrase field); amends
  [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) (the field's
  place and what answers a key) and
  [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) (the boot
  screen is still once a passphrase is asked). Their bodies are not edited.

## Context

Saman's review of the login screen (2026-12-15): the password row was
visually busy (thirteen small feathers fanned in a curve over the hairline,
seven of them lit in a pattern that turned at every key, a glint running
along the line), it sat close under the Simurgh, and every key sent a band
of gilt light across the bird; a wrong password shook its wings. He asked
for a field that is very simple and beautiful, with real distance from the
bird, and for no light across the bird while typing.

## Decision

1. **A row of dots.** The field is one small round saffron dot for each
   character typed, centred on the screen, all one size on one row, as
   every login screen people know draws them, up
   to as many as the line holds (`Zafaran.js` `dotsMax`, 12 to 13 on
   common screens; more characters add no dot). Under the row a still
   saffron hairline at 0.6 (`lineAlpha`), one length typed or not
   (0.66 of the bird's width). Nothing glints, breathes or runs along it:
   a key adds or takes away a dot, which fades in or out in 90 ms in
   place while the row slides 110 ms to stay centred, and that is all
   that moves.
2. **Well clear of the bird.** The dots' row stands 0.36 of the bird's
   height under it (`dotY`), the hairline 1.9 dots under the row; a dot is
   0.026 of the bird's width (at least 6 px), a dot's step two dots. The
   Caps Lock and layout hint is 1.35 dots tall, 1.2 dots under the line;
   PAM's words follow under it. Every size still follows the bird's, so
   every screen and scale is the same picture.
3. **No light across the bird.** A key sends nothing across the Simurgh;
   its opening light trace on appearance (ADR 0077) is kept and runs on
   while the password is typed, ended only by Return as before (Saman,
   2026-12-16); a wrong password shakes
   nothing (the shiver is gone). It is said by the field emptied, the
   hairline in ember until the next key and "Wrong password" in words, as
   before (audit UI-6). The bird turns gilt and holds still at a good
   password (ADR 0074), unchanged.
4. **Tab, Esc, a username, the progress line**: unchanged from ADR 0072,
   0074, 0081 and 0162, with the dots in place of the wing: Tab crossfades
   the dots into the password in gilt on the dots' row and hides it again
   at once.
5. **The boot screen's passphrase is the same field.** `simurvan.script`
   lays it out as `Zafaran.js` does (at scale k, the screen's height over
   900), from one sheet of every dot size from 6 to 48 px
   (`dots.png`, drawn by `make-boot-art.py`), `DOTS_CAP` sprites made
   once. Once a passphrase is asked the boot screen is still: the bird
   whole, its halo steady, no sheen, no mote, nothing at a key.

## Consequences

- **The password's length is on the screen again**, up to the line's
  room, as on every mainstream login screen. ADR 0081 hid it at a cost in
  calm that Saman judged not worth paying; someone looking over a
  shoulder sees how many characters were typed, as they do on other
  systems. Passwords longer than the line holds all look the same.
- The feather, wing and glint images are gone (`feather.png`,
  `feather-ember.png`, `glint.png`, `wing-*.png`); the Caps Lock images are
  redrawn at their new sizes; `boot-art.sha256` and `Handoff.coverArt`
  follow.
- The ISO E2E's judges read the new place: `check_splash.field_layout`
  (still reading the wing's hairline too, so the login bench can time a
  build from before this ADR) and `check_reveal.field_band`; the pixel
  fixtures `greeter-dots-*.png` are the field as Qt draws it. The dot's
  floor of 6 logical pixels puts the field a few device pixels lower on a
  screen drawn at scale 2 (QEMU's qxl at 1024x768: 8 px, GPU E2E run
  49664596940), so `field_layout` is read at the scales
  `FIELD_SCALES` names (`greeter-dots-scale2.png` is that run's frame).

## Tests

`tests/login_dots_test.sh` (Qt's own renderer at 1024x768, 1920x1080,
2560x1600: a dot a character, centred, round, one row; more than 0.3 of
the bird's height of night between bird and dots; 40 keys make no item;
typing with motion on changes no pixel of the bird or off the dots' row;
a wrong password: no dot, ember line, bird still; Tab; the hint's size and
place) replaces `feather_wing_test.sh`, and fails on the code before (21 of
27). `tests/boot_dots_test.sh` and `tests/boot_caps_test.sh` (the real
script in plymouthd, nine sizes), `tests/boot_screen_test.sh` (one layout
in `Zafaran.js`, `simurvan.script` and `make-boot-art.py`),
`tests/greeter_test.sh`, `tests/shell_logic_test.sh`,
`tests/pixel_checks_test.sh`, `tests/qmp_shots_test.sh`.
