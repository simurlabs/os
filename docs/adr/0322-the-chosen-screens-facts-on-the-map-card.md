# ADR 0322: The chosen screen's facts on the map card

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0321 (a screen's size and pixel density from its EDID), ADR 0254 (the map), ADR 0287 (only what is needed)
- Changes files: `shell/services/Display.js` (`facts`, `inchText`), `shell/panels/pages/DisplayPage.qml` (the facts row, the tiles' room); tests `tests/shell_logic_test.sh`

## Context

Saman asked (2026-12-25) for a screen's name, refresh rate and pixel
density in the Display panel, said better than elsewhere and without
clutter. Of the two renders offered he approved, at 11:35, one quiet row
at the bottom of the map card for the chosen screen: the resolution at
the left; its size in inches, its pixel density and its refresh at the
right. The row is read, never pointed at: no hover, no tip, no pointer of
its own.

## Decision

1. **`Display.facts(screen)`** (pure): `res` ("3840 × 2160"), `inches`
   ("27", "15.6": a whole size whole, else a tenth), `ppi` (whole), `hz`
   (whole Hz, as the summary rounds it). Size and density come from
   `monitors list` (ADR 0321) and are both empty when the EDID gives no
   size that fits, never one without the other; `hz` empty when unknown;
   `null` without a screen or a mode.
2. **The row** sits inside the map card, under the tiles, 36 px at text
   scale 1: the resolution in the text colour at the left; then each
   fact as its figure with a small quiet unit (`in`, `ppi`, `Hz`), every
   figure in the text colour (Saman, 2026-12-25 15:44: the density not
   in the accent), tabular figures throughout. A fact
   that is empty is left out, not shown as a dash. It names no screen:
   the chosen tile already does.
3. **The tiles keep their room.** The card grows by the row's height and
   the tiles are laid out in `map.desk`, the card above the row, so the
   drawing is the same size as before.
4. **No pointer.** The row holds no `MouseArea`, `HoverHandler`, tip or
   cursor: a press on it does what a press on the card's empty field
   does. Its words reach a screen reader as one static line.
5. The facts are the chosen screen's as it is now (`root.cur`), not a
   change waiting to be tried; the summary line says those.
6. With one screen there is no map (ADR 0254), so no row: the summary
   already says its resolution and refresh. Whether one screen gets its
   size and density elsewhere is Saman's to decide.

## Consequences

- One look tells a 27-inch 4K screen (163 ppi) from a 27-inch QHD one
  (109 ppi), the number that decides how sharp text is.
- Tests: `Display.facts` and `inchText` in `tests/shell_logic_test.sh`
  (all four, a tenth, no size, high refresh, none), and source checks:
  the row reads `Display.facts(root.cur)`, the tiles use `map.desk`, and
  the row holds nothing that takes the pointer.

Not checked: real screens; the row with a text scale above 1.5.
