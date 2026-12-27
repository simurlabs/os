# ADR 0350: A panel slider's knob fits inside its row's light

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0200 (how a panel row answers), ADR 0246 (round knob), ADR 0293 (the halo breathes), ADR 0298 (glass), ADR 0302 (glass sliders), ADR 0346 (one light)
- Changes: `shell/services/Theme.qml` (`rowBleed`, `rowBleedY`, `sliderKnob`, `sliderKnobLit`, `sliderHalo`, `sliderInset`), `shell/components/Feel.qml` (its bleed from the tokens), `shell/components/VolumeRow.qml`, `tests/slider_fit_test.sh` (new, in CI's QML job), `tests/shell_sliders_test.sh`, `tests/shell_sound_test.sh`

## Context

Saman: in the Sound and Display pages, when a slider row is under the
pointer or lit by the keys, the round knob sticks out of the row's light.

Every slider on those pages is one `VolumeRow` (output, microphone, each
app, brightness of the built-in screen and of each screen). Its light is
`Feel`, which reaches 8 px past the row at the sides and 2 px above and
below. The track ran the row's full width with its centre 43 px down a
52 px row, so the light's foot was 11 px below the knob's centre: the
knob (16 px, 18 px when chosen) kept only 2 to 3 px to the foot against
8 px at the sides, and its halo (up to 36 px across while chosen and
breathing with an app's sound) crossed the foot and, at the ends of the
track, the light's sides. Nothing tied the knob's size to the room the
row left for it; each was a literal of its own.

## Decision

- The knob's sizes are Theme tokens: `sliderKnob` 16 at rest,
  `sliderKnobLit` 18 chosen, `sliderHalo` 4 the halo's ring, and
  `sliderInset` 6 the gap kept between the most the knob ever draws and
  the row's light. The light's bleed is `rowBleed` 8 and `rowBleedY` 2,
  which `Feel` now reads.
- `VolumeRow` derives its geometry from them. `reach` = `sliderKnobLit`
  / 2 + `sliderHalo` is the radius of the lit knob with its halo; the
  track is inset by `pad` = `reach` + `sliderInset` - `rowBleed` at both
  ends, and the row is tall enough that the light's foot is `reach` +
  `sliderInset` below the track's centre. So at either end of the travel
  the lit footprint keeps exactly `sliderInset` to the light's side and
  to its foot, and the knob at rest keeps the same, larger gap on all
  three sides.
- The knob's centre runs the whole (inset) track, unclamped; the halo is
  capped at 2 x `reach` whatever the sound's pulse, so the pulse breathes
  in its tint, never past the room.
- The drag area still reaches the row's edges: it extends `pad` past the
  track and subtracts it, so a press at the row's start is 0. Above the
  track it reaches only up to the foot of the mute icon's click target
  (the icon plus `muteReach`), never into it, so a click anywhere on the
  icon's target mutes and never moves the level.
- The track sits 4 px higher (36 px), so the row grows only from 52 to 56
  px; the microphone test's wave keeps its 8 px below.
- The rule holds for the pointer's glass and the keys' light alike (they
  are the same `Feel`), and in logical pixels, so at scale 1 and 2.

## Consequences

- `tests/slider_fit_test.sh` lays out the real `VolumeRow` with Qt's
  qmltestrunner and checks, at values 0, 50, 100 (and 0, 100, 150 on a
  line past 100), at rest, chosen and breathing, that the knob and its
  halo are inside the light with at least `sliderInset` on every side and
  clear of its round corners, and that the gap at the ends is even (left
  = right = foot) at three widths. It failed before (foot gap 3 px).
  It also clicks the top, middle and foot of the mute icon's target
  (each mutes, the level stays) and just below it (the level moves, no
  mute), and checks the two targets do not overlap.
- The groove now starts 11 px in from the row's icon instead of under it.
- `LineSlider` (launcher tiles) and `SliderRow` do not sit in a row's
  light and are unchanged.
