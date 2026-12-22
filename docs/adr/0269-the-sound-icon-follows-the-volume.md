# ADR 0269: The sound icon follows the volume

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Amends: ADR 0190 (the bar's sound cell), ADR 0193 (the OSD)
- Changes: new `shell/components/SoundIcon.qml`; `shell/bar/Bar.qml`, `shell/bar/Osd.qml`; `tests/shell_sound_test.sh`

## Context

Saman (2026-12-23), after the Wi-Fi fan (ADR 0268): the same quality for
sound, and the icon must really change as the volume changes. The sound
cell and the OSD drew one stroked speaker with waves whatever the level,
and another drawing when muted.

## Decision

1. **A filled speaker and three waves**, the waves faint, lit one by one
   as the volume rises: none at 0, one up to a third, two up to two
   thirds, three above. From the default sink's own volume, so every
   change shows at once.
2. **Muted (or at 0): the same speaker, its outline alone, no waves, and
   a cross in front of it** (Saman's choice).
3. **The bar's sound cell and the volume OSD** draw it; the other places
   that name the volume icon (sliders, the menu) keep the line icon.
4. Smooth as every icon (ADR 0267), at 20 px beside the Wi-Fi fan.

## Consequences

- The bar shows the level at a glance without the number. The number
  beside it stays where it was (the bar's full mode).
