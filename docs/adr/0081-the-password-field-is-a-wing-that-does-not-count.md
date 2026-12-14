# 0081. The password field is a wing that does not count

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 2 (a hairline that grows a step a character and a feather a character) and decision 4 (how the field answers a key and a wrong password), for the login screen only; decision 9 (the boot screen's passphrase is the same field) is not changed here, see Consequences
- Builds on: [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (from Return the field is the progress line), [0077](0077-the-login-screens-entrance-draws-the-simurghs-lines.md) (nothing in the field waits for the entrance), audit LOGIN-TAB (a password shown with Tab is shown for that attempt only)

## Context

Saman, 2026-12-10 02:53 +03:30: a creative, excellent redesign of the
login screen's password field, with the authority to decide it. The field
of ADR 0072 is a saffron hairline that grows from its centre a step for
each character, up to 32, and a small feather for each character, up to 24
(`shell/greeter/Zafaran.js`, `lineWidth` and `featherCount`;
`Hairline.qml`, the feathers' `ListModel` and the line's width). Both
say how long the password is to anyone who can see the screen: a glance
over the shoulder counts the feathers, or reads the line's length, of any
password up to 24 characters exactly.

Saman's brief, decided as "the feather wing": the feathers fan along an
arc echoing the Simurgh's wing instead of a flat row; a fixed wing of N
feathers lit in a pattern that turns at each key, so the exact length is
not readable over the shoulder; each key sends a soft saffron glint from
the centre along the hairline; a wrong password loosens the feathers,
which drift a few pixels, turn ember and fade, and the field empties; Tab
crossfades the feathers into gilt letters in about 120 ms and the reveal
resets on Return, a wrong password and another person (LOGIN-TAB, kept as
merged); a tiny gilt hint under the line for Caps Lock or a layout other
than the default, only when relevant; reduced motion is static; a key
costs at most one small image and no dropped frame. The third-party distro is learn-only
here as everywhere: nothing of its code, art or text.

## Decision

1. **A wing of 13 feathers, always.** Over the hairline, `Z.wing` (13)
   saffron feathers stand along a curve that rises to its tips by 0.6 of a
   feather (`Z.wingPlaces`): the middle one upright, the others leaning out
   up to 32° (the left half mirrored), the outer ones a little longer
   (0.88 to 1.18 of a feather), the whole wing narrower than the open line
   and between the bird and the line on every screen. All 13 are made once
   per screen size; with nothing typed they rest at 0.16 of their light,
   so the wing is there, quietly.
2. **It does not count.** Anything typed lights `Z.wingLit` (7) of them,
   whatever the length: feather i is lit when (i x 5 + turn) mod 13 is under
   7 (`Z.wingLight`). Each change of the text (a character typed or taken
   away) moves the turn on by 3, so a key relights a few feathers, never
   none and never all; each attempt starts its turn at a random place
   (`seed`), so a pattern does not say how many keys were pressed either.
   The hairline is at rest with nothing typed and one length, the rest and
   a step for each feather of the wing (`layout.lineOpen`), with anything
   typed (`Z.lineWidth`). What the screen still says, as any field that
   answers a key must: that something is typed, and that a key was pressed.
3. **A glint per key.** Each change of the text sends one glint
   (`art/glint.png`, saffron #D9B66C, two soft points of light near the
   ends of a faint thread): centred on the line, it widens from the centre
   to the line's length, so the two points run from the centre to the
   ends, fading as they go (2.6 motion units, 416 ms at the default). A key
   during a glint starts it again. The bird's own glint (ADR 0072
   decision 4) is unchanged.
4. **A wrong password sheds the wing.** The feathers lit when the password
   was given in are drawn again in ember (`art/feather-ember.png`, the
   feather with an ember vane): they loosen, drift a few pixels out and
   down (0.22 of a feather) and turn a little further out, and fade (4.5
   motion units); the field is empty (Return emptied it); the line turns
   ember until the next key, as before. The next key ends the shedding.
5. **Tab: the wing becomes gilt letters.** The feathers fade out and the
   password in gilt fades in over `Z.revealMs` (120 ms). Hiding it again,
   by Tab, Return, a wrong password or another person (LOGIN-TAB, whose
   wiring and tests are kept as they are), is at once: the letters never
   stay on the screen a moment longer, only the feathers fade back in.
6. **A hint only when there is something to heed.** Under the line, in
   gilt at 0.6 of a feather's height: "Caps Lock" when Caps Lock is on,
   the layout's name (for example "Persian") when the keyboard is on
   another layout than the one the login screen started with, the
   machine's first (ADR 0078), or both. Caps Lock is read from the keys
   (a letter's case against Shift; the Caps Lock key turns it) and from the
   login screen's Hyprland (`hyprctl devices -j`, the main keyboard's
   `capsLock` and `active_keymap`), asked once the first frame is on the
   screen and again at each `activelayout` event, never on the first
   frame's way. Nothing is said otherwise; PAM's words, when there are any,
   move down by the hint's height.
7. **Cheap, and still with motion reduced.** A key changes the opacity of
   feathers that exist and moves one small image, the glint: it makes no
   image (the old field appended one feather per key), so typing never
   waits on drawing. Only images, opacity, position, rotation and scale
   move, on Qt's animation clock: no shader, no canvas, software rendering
   too. With motion reduced nothing fades, drifts or glints: the lit
   feathers change at once, the shed feathers stay, still and ember, until
   the next key, and the letters show at once.
8. **The rest is unchanged.** From Return the field is the progress line
   (ADR 0074; the wing goes with the field), the cover draws no part of the
   field (ADR 0079), the layout of the bird and the line is the boot
   screen's.

## Consequences

- The boot screen's passphrase field (`simurvan.script`, ADR 0072
  decision 9) still grows its line and draws a feather a character: the
  two fields now differ in that. Bringing the wing to Plymouth's script is
  its own change (its script language has no animation clock or mirrored
  images; the pattern and a fixed line are possible there).
- Two images more in the greeter's art (`feather-ember.png`, `glint.png`,
  drawn by `make-boot-art.py`, pinned by `boot-art.sha256`; the existing
  images are the same bytes).
- The login screen's Greeter imports `Quickshell.Hyprland` and runs
  `hyprctl devices -j` once after its first frame and at each layout
  change.
- The ISO E2E's judge of a password shown with Tab (`check_reveal.py`) no
  longer expects the field typed again to be the same picture (the wing
  lights other feathers): it checks that the gilt characters are gone and
  feathers are lit, which a still-shown password fails as before.
- `Handoff.coverArt` changes (Zafaran.js is part of what the cover's
  picture is drawn from), so a cover picture made by the old code is never
  shown.

## Test

- `tests/feather_wing_test.sh` (qmltestrunner offscreen, Qt Quick's
  software renderer, the bird and the field over the night, at 1024x768,
  1920x1080 and 2560x1600): a password of 1, 2, 5, 8, 13, 24, 32, 33, 64 or
  100 characters is the same picture; typed key by key always 13 feathers,
  7 lit, the line one length; a key relights some feathers, never all; 40
  keys make no image; the wing rises to its tips, the middle upright, every
  feather whole between the bird and the line; the glint runs from the
  centre and is drawn on the line, none with motion reduced; the ember
  shedding drifts and fades (static with motion reduced, gone at the next
  key); Tab's crossfade and the hide at once; the Caps Lock and layout
  hint, only then.
- `tests/shell_logic_test.sh`: `Z.lineWidth`, `Z.wingLight`,
  `Z.wingPlaces`, `Z.capsFrom`, `Z.keyboard`, `Z.hint`.
- `tests/greeter_test.sh`: the wiring; `tests/greeter_keys_test.sh`
  (LOGIN-TAB) unchanged and passing; `tests/pixel_checks_test.sh`:
  `check_reveal.py` and the other judges on the wing as Qt drew it.
- The ISO E2E's boot 2 (LOGIN-TAB: typed, Tab, refused, typed again) on
  the real login screen.
