# ADR 0287: The Display panel: only what is needed

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0286 (the Battery panel, the panels' pills)
- Changes: ADR 0254, ADR 0214 (the Display panel's layout and words); every `VolumeRow` (its look)
- Changes files: `shell/panels/pages/DisplayPage.qml`, `shell/services/Display.js`, `shell/components/VolumeRow.qml`; tests

## Context

Saman (2026-12-23), after the Battery panel: the same for Display. The
panel opened on a title, a large line naming the screen, a line of
numbers (size, rate, text size, the space it leaves), a map with a hint
under it, a line counting the screens (which showed `main:` with no name
when the main screen's word was empty), a word after Night light, the
connector's name after the screen, a hint after Main screen, the size
and rate on each tile, the space a text size leaves, and a row of key
hints. A screen reader and the keys need the numbers; a person looking
at the panel does not.

## Decision

1. **No title from the bar** (`Display` and Back only when opened from
   another page). **No large line and no line of numbers**; the screen's
   name and numbers stay on the panel for a screen reader. What the panel
   says (Kept, Put back, a change waiting) shows only while there is
   something to say.
2. **The map only with two or more screens**: one screen needs no map,
   and the panel opens on brightness. Identify is an eye at the map's
   corner. No hint under the map; tiles show their name (and what they
   copy), not their size and rate.
3. **Try and keep only while a change waits.** No line counting the
   screens.
4. **Brightness, Night light, then the chosen screen**: Use this screen,
   Main screen, Shows, Text size, Rotation, and Variable refresh only
   where the screen says it takes it (`vrr_capable === true`; it was
   `undefined` on some screens and Qt warned). No words after the rows.
5. **Text size offers whole and quarter steps** (1×, 1.25×, 1.5×, 1.75×,
   2× ...), and the size in use or chosen even when it is neither, so a
   screen never loses its size (`Display.niceScales`).
6. **Chips as the panels' pills** (ADR 0286): the one in use is the accent
   pill; one chosen to try wears the accent's edge on a quiet fill; the
   rest a hairline that brightens under the pointer.
7. **Sliders** (every `VolumeRow`, so Sound too): the level in the accent
   with the same gentle gradient, a lighter knob ringed by the panel's
   colour, a soft halo while it is chosen or held.
8. **No key hints row**; the keys work as before (ADR 0189, 0200).

## Consequences

- Tests: `tests/shell_display_test.sh` and `tests/shell_hci_test.sh` hold
  the new layout; `tests/shell_logic_test.sh` holds `niceScales`.
