# 0082. The login screen's Simurgh takes the light of the hour

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 1 (the login screen's bird is the boot screen's saffron bird, at every hour), for the login screen only and only while it waits for the password
- Builds on: [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) (the login screen's first frame is the boot screen's frame), [0077](0077-the-login-screens-entrance-draws-the-simurghs-lines.md) (nothing waits for the light), [0079](0079-the-covers-first-frame-is-the-login-screens-picture-of-it.md) (the cover's first frame is one picture)

## Context

Saman, 2026-12-10 02:47 +03:30, approved the time-of-day login light as
its own decision: the Simurgh on the login screen is lit as the hour is,
"very clean, high quality", with a pixel test. His palette, from a mock of
the four hours (bird, halo, halo's strength): dawn `#F1D69C`, halo
`#EFC98A`, 0.52; noon `#D9B66C` (saffron, today's bird), halo saffron,
0.62; dusk `#E0995A`, halo `#E28A48`, 0.68; midnight `#CC8758` at 0.88 of
its light, halo `#C2623A`, 0.50. The night behind the bird is unchanged,
no text is added, the change is imperceptible, and with motion reduced it
is fixed.

Saman, 2026-12-10 18:05 +03:30, binding for this decision: clean and
simple, very few effects, "creatively clean" so that it delights on
sight. Simurvan is a global OS: nothing regional or of one calendar is a
default (no festival, no regional theming). The light of the hour is a
quiet, restrained change of the light's colour and warmth only: no added
animation, particle or decoration; the hours come from the machine's own
local clock, the same for every region.

So the restraint is the design. Nothing new is drawn on the screen: the
same bird, the same halo, the same night, the same field. Only the colour
of the bird's light moves, the way a room's light warms towards evening,
and it moves so slowly that it is never seen moving. A light that follows
the sun's position at the machine's place (from the time zone's
coordinates) was considered and not taken: it needs a place, which a
global OS should not guess at the login screen, and a wall clock is what
the person reads the hour from.

Today the login screen's bird is saffron at every hour
(`shell/greeter/Zafaran.js:12`, `art/simurgh.svg`, `art/halo-hd.png`,
`Simurgh.qml`). Three things it must keep: its first frame is the boot
screen's picture of the bird (ADR 0076: Plymouth's saffron bird, kept on
the screen until the login screen's first frame); nothing is added to the
login's way (ADR 0077's rule, ADR 0074's speed line); and the desktop's
cover's first frame is one picture the login screen makes while it waits
(ADR 0079, `Handoff.coverArt`).

## Decision

1. **Four lights by the local clock.** `Z.hours` holds Saman's palette:
   dawn, day, dusk and night, each a colour for the bird, one for its halo
   and the halo's strength (night's bird is `#CC8758` at 0.88 over the
   night, baked as `#B77A52`, so the bird stays opaque). `Z.hourLight`
   gives each a weight from the minute of the local day (the machine's
   clock and time zone, nothing else), through fixed keys
   (`Z.hourKeys`): night until 04:30, to dawn by 05:30, dawn until 07:00,
   to day by 08:30, day until 16:30, to dusk by 17:30, dusk until 19:00,
   to night by 20:30. Between two keys the weights blend smoothly
   (smoothstep); they always sum to 1 and at most two are not zero. The
   same hours in every region.
2. **A change of light only.** Over the saffron bird (`art/simurgh.svg`,
   unchanged, always drawn as before) the bird of each other light
   (`art/simurgh-{dawn,dusk,night}.svg`, the same outline in one colour)
   is drawn at the opacity that makes the stack the weighted mix exactly
   (`Z.birdLayers`: light k at w_k over the sum of the weights up to k).
   The halo is the saffron halo and the halos of the other lights
   (`art/halo-{dawn,dusk,night}.png`, `halo-hd.png`'s blur in their
   colour), each at its weight, the group raised by `Z.haloGain` so a mix
   of two is as strong as either alone, at the weighted strength
   (`Z.glow`), breathing as before. Nothing else is added: no new motion,
   no particle, no decoration, no text. Opacity only, so any GPU and
   software rendering draw it. A light's images load only while its weight
   is not zero, off the first frame's way (asynchronous).
3. **The first frame is still the boot screen's.** The login screen has
   no light until its first frame is on the screen (`sayDrawn`, ADR 0076);
   then the bird's light moves from the boot screen's saffron to the
   hour's over `Z.lightMs` (8 s), slower than its breath, so it is not seen
   to change. While the screen waits the clock is read again each minute,
   and each change moves the same way.
4. **With motion reduced it is fixed.** The hour is read once, after the
   first frame, and its light set at once; it is not read again while the
   screen waits.
5. **A good password is gilt at every hour, and the cover is one
   picture.** When the password is accepted (`held`) the light is let go:
   the bird turns gilt over it as before and its halo returns to saffron
   at 0.75, the same picture at every hour. The cover's scene
   (`CoverScene.qml`) draws the bird held and with no light, so its
   picture and the one the login screen makes of it (ADR 0079) are
   unchanged, pixel for pixel, at every hour, and load none of the new
   images. `Handoff.coverArt` changes only because `Simurgh.qml` and
   `Zafaran.js`, which the picture is drawn from, changed.
6. **Unchanged.** The night, the field (its line, its wing, its words),
   the bird's place and size, its entrance, glint and shiver, the boot
   screen (Plymouth's bird stays saffron), the desktop and its theme.

## Consequences

- Six images more in the greeter's art (three SVGs of about 36 KB, three
  PNGs of about 210 KB), drawn by `make-boot-art.py`, pinned by
  `boot-art.sha256`; the existing images are the same bytes.
- The login screen runs a timer each minute while it waits (none with
  motion reduced). No process, no file read, nothing on the first
  frame's way.
- Outside the day the login screen's bird is no longer the boot screen's
  colour: it leaves it in the first eight seconds after the first frame.
- A machine whose clock or zone is wrong gets the light of the wrong hour.
- The ISO E2E's judges of the login screen look for a warm bird on the
  night (`check_splash.shows_boot_screen`: red at least 150 and 60 over
  blue); every light passes (the darkest, night's bird `#B77A52`: 183 red,
  101 over blue).

## Not in this decision

- The boot screen (Plymouth) taking the hour's light: it would have to
  agree with the login screen's first frame.
- The desktop's theme following the hour.

## Test

- `tests/login_light_test.sh` (qmltestrunner offscreen, Qt Quick's
  software renderer, the bird and the field over the night, at 1024x768,
  1920x1080 and 2560x1600): with no light the picture is the boot screen's
  bird and none of the new images is loaded; each of the four lights
  colours the bird's body and its halo as the palette says; a mix of two
  is the mix; held, every light is the same picture as the held bird with
  none; the change starts from the boot screen's colour and arrives in
  `Z.lightMs`; with motion reduced the light is there at once; nothing but
  the bird's pixels changes.
- `tests/shell_logic_test.sh`: `Z.hourLight` (each band, each blend, the
  weights always sum to 1, every minute of the day), `Z.birdLayers`,
  `Z.haloGain`, `Z.glow`.
- `tests/greeter_test.sh`: the palette's copies (`make-boot-art.py`), the
  wiring (no light before the first frame, the cover's bird has none, the
  minute's timer not with motion reduced), the images pinned.
