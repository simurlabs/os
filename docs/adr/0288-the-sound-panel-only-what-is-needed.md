# ADR 0288: The Sound panel: only what is needed, and alive

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0286 (the panels' pills), ADR 0287 (the panels' sliders)
- Changes: ADR 0198, ADR 0213 (the Sound panel's layout, its output meter)
- Changes files: `shell/panels/pages/SoundPage.qml`, `shell/services/Sound.js`; tests

## Context

Saman (2026-12-23): the Sound panel needs the most work, and its live
level must be better and more beautiful. It opened on a title with the
mute switch, the output's name in large type, a line of the level and
the apps playing, "Plays on" and "Listens with" over the device chips,
twelve small cells on the output's row and a row of key hints.

## Decision

1. **The level, large** (40 px, the `%` in the accent; `Muted` when
   muted), **with the switch that mutes all sound beside it** (its
   behaviour unchanged, Saman 2026-12-17). No title from the bar; no
   summary line (its words stay for a screen reader).
2. **The sound itself as a wave**: the output's level every 50 ms for the
   last 2 seconds as 40 soft bars, mirrored about the middle, older bars
   fading back to the newest in a lighter accent. The level is in
   decibels from -30, cubed (`Sound.waveLevel`), so music, which peaks
   mostly between -12 and -3 dB, rises and falls over the whole height
   instead of standing at the top. It runs only while the panel is open
   and lies flat while muted. It is the level over time from PipeWire's
   peak monitor, not a frequency spectrum.
3. **Devices as pills**, only when there is a choice: the one in use is
   the panels' accent pill; their labels are for a screen reader.
4. **One slider per sound**; the output's row no longer has cells (the
   wave says it). The microphone's test (T) keeps its cells.
5. The line saying who listens to the microphone stays, in amber.
6. **No key hints row**; the keys work as before.

## Consequences

- Tests: `tests/shell_sound_test.sh` holds the layout; `tests/shell_logic_test.sh`
  holds `waveLevel` and `pushWave`.
